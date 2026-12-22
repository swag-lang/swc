//! Format: JPEG 2000 Part 1 and high-throughput Part 15 image decoder.
//! Supported: JP2, JPH and raw codestreams, reversible 5/3 and irreversible 9/7, layered packets.
//! Role: Reconstructs tiles from Tier-1 coefficients and stores the packed image.
//

#global namespace Jp2

using Core, Core.Errors

private const DecoderFormat: ImageFormat = {"JPEG 2000", ".jp2;.j2k;.j2c;.jpc;.jph;.jhc"}

internal struct Decoder {}

private struct DecodeCancelledError
{
    using base: Swag.BaseError
}

private func undoMaximumShift(samples: [..] s32, shift: u32)
{
    let threshold = 1_s64 << shift
    for ref sample in samples
    {
        let value     = cast(s64, deref sample)
        let magnitude = Math.abs(value)
        if magnitude >= threshold
        {
            let restored = magnitude >> shift
            deref sample = cast(s32, value < 0 ? -restored : restored)
        }
    }
}

private const MaximumBlockArea = 4096

private struct CoefficientJob
{
    block:    *const CodeBlock
    band:     *const PacketBand
    roiShift: u32
}

// Counts the lanes of a step that covers the given pixels.
internal func laneCount(pixels: u64)->u32
{
    if pixels < 65_536 or not Memory.workerAllocator()
    {
        return 1
    }

    // The calling thread runs the first lane. The limit bounds the scratch buffers of the lanes.
    return Math.min(Swag.workerCount() + 1, 16_u32)
}

// Runs a step once per lane. Lanes must write to disjoint memory.
internal func runLanes!{T}(work: *T, lanes: u32, step: func(*T, u32, u32) fail) fail
{
    var jobs: Swag.TaskGroup
    for lane in 1 until lanes
    {
        jobs.spawn(func|work, lane, lanes, step|() fail
        {
            try step(work, lane, lanes)
        })
    }

    try step(work, 0, lanes)
    try jobs.join()
}

// Runs a step whose lanes share a list of items, and reports the first failing item in file order.
private func runOrderedLanes!{T}(work: *T, lanes: u32, step: func(*T, u32, u32) fail) fail
{
    var error: Swag.Error
    catch { try runLanes(work, lanes, step) } into error
    {
        // Several lanes can fail. A single lane stops at the item that a serial decoder reports.
        if lanes > 1
        {
            try step(work, 0, 1)
        }

        try error.raise()
    }
}

private struct CoefficientScratch
{
    buffer:   [MaximumBlockArea] s32
    wide:     Array!{s64}     // Coefficients of samples above 16 bits.
    segments: Array!{Jp2Tier1.Segment}
}

private func reconstructWideBlock(target: [..] s64, stride: u32, source: *const Jp2Tier1.HtBlock, scratch: *Array!{s64}) fail
{
    scratch.resize(cast(u64, source.width) * source.height)
    try Jp2Tier1.decodeHtBlock!{s64}(scratch.toSlice(), source)
    for y in cast(u64, source.height)
    {
        let output = target.buffer + y * stride
        let input  = scratch.storage() + y * source.width
        for x in source.width
        {
            // The block decoder adds the midpoint in half units, including for negative coefficients.
            output[x] = input[x] / 2
        }
    }
}

#[Swag.Inline]
private func reconstructBlock!{Sample}(target: [..] Sample, width, height: u32, style: u8, job: CoefficientJob, scratch: *CoefficientScratch) fail
{
    const Orientations: [4] Jp2Tier1.Orientation = [.LL, .HL, .LH, .HH]
    if Swag.isCancelled()
    {
        fail DecodeCancelledError{"JPEG 2000 decoding was cancelled"}
    }

    let block       = job.block
    let band        = job.band
    let blockWidth  = block.bounds.width()
    let blockHeight = block.bounds.height()
    let x           = band.offsetX + block.bounds.x0 - band.bounds.x0
    let y           = band.offsetY + block.bounds.y0 - band.bounds.y0
    if x >= width or
       y >= height or
       blockWidth > width - x or
       blockHeight > height - y or
       blockWidth * blockHeight > MaximumBlockArea
    {
        fail InvalidFormatError{"JPEG 2000 code block is outside its plane"}
    }

    let start = cast(u64, y) * width + x
    var source: Jp2Tier1.HtBlock = {
        blockWidth, blockHeight, block.bitPlanes, band.quantization.magnitudeBits, block.passes,
        (style & 8) != 0, cleanup: [], refinement: []}
    if style & HighThroughput
    {
        source.cleanup    = block.segments[0].bytes.toSlice()
        source.refinement = block.segments[1].bytes.toSlice()
    }

    #static if Sample == s64
    {
        if not (style & HighThroughput)
        {
            fail UnsupportedFormatError{"JPEG 2000 samples above 16 bits need high-throughput blocks"}
        }

        try reconstructWideBlock(target[start to], width, ref source, ref scratch.wide)
    }
    else
    {
        let coefficients = scratch.buffer[until blockWidth * blockHeight]
        if style & HighThroughput
        {
            try Jp2Tier1.decodeHtBlock!{s32}(coefficients, ref source)
        }
        else
        {
            scratch.segments.count = 0
            for ref segment in block.segments
            {
                scratch.segments.add({segment.bytes.toSlice(), segment.passes})
            }

            try Jp2Tier1.decodeBlock(coefficients, blockWidth, blockHeight, Orientations[band.orientation], block.bitPlanes, style, scratch.segments.toSlice(), job.roiShift)
            if job.roiShift
            {
                undoMaximumShift(coefficients, job.roiShift)
            }
        }

        #static if Sample == s32
        {
            try storeQuantized53(target[start to], width, coefficients, blockWidth, blockHeight)
        }
        else
        {
            try storeQuantized97(target[start to], width, coefficients, blockWidth, blockHeight, band.quantization)
        }
    }
}

private struct CoefficientWork!{Sample}
{
    target:        [..] Sample
    jobs:          [..] const CoefficientJob
    width, height: u32
    style:         u8
    next:          u64     // First job that no lane has taken.
}

private func reconstructBlocks!{Sample}(target: [..] Sample, component: *const PacketComponent, width, height, levels: u32, style: u8, useWorkers: bool) fail
{
    const MaxJobs = 16_384_u64
    let lanes      = useWorkers ? laneCount(cast(u64, width) * height) : 1_u32
    let distribute = lanes > 1
    var jobs:    Array!{CoefficientJob}
    var scratch: CoefficientScratch
    for ref res, index in component.resolutions where index <= levels
    {
        for ref band in res.bands
        {
            for ref precinct in band.precincts
            {
                for ref block in precinct.blocks where block.passes
                {
                    let job = CoefficientJob{block, band, res.roiShift}
                    if distribute and jobs.count < MaxJobs
                    {
                        jobs.add(job)
                    }
                    else
                    {
                        try reconstructBlock!{Sample}(target, width, height, style, job, ref scratch)
                    }
                }
            }
        }
    }

    if not distribute or jobs.count < cast(u64, lanes) * 4
    {
        for job in jobs
        {
            try reconstructBlock!{Sample}(target, width, height, style, job, ref scratch)
        }

        return
    }

    // Code blocks are independently entropy coded and occupy disjoint rectangles in their bands.
    var work = CoefficientWork!{Sample}{target, jobs.toSlice(), width, height, style}
    try runOrderedLanes(ref work, lanes, func(input, _, lanes) fail => try reconstructLane!{Sample}(input, lanes))
}

private func reconstructLane!{Sample}(work: *CoefficientWork!{Sample}, lanes: u32) fail
{
    // The cost of a block follows its coded size, so that lanes take the next block when they are free.
    var scratch: CoefficientScratch
    var index = lanes > 1 ? Swag.atomicAdd(ref work.next, 1) : 0_u64
    while index < work.jobs.count
    {
        try reconstructBlock!{Sample}(work.target, work.width, work.height, work.style, work.jobs[index], ref scratch)
        index = lanes > 1 ? Swag.atomicAdd(ref work.next, 1) : index + 1
    }
}

internal func reconstructComponent!{Sample}(target: [..] Sample, component: *const PacketComponent, bounds: Rect, coding: *const Coding, levels: u32, useWorkers = false) fail
{
    let width  = bounds.width()
    let height = bounds.height()
    try reconstructBlocks!{Sample}(target, component, width, height, levels, coding.style, useWorkers)

    #static if Sample == s32
    {
        try inverse53(target, width, height, bounds.x0, bounds.y0, levels, useWorkers)
    }

    #static if Sample == s64
    {
        try inverse53Wide(target, width, height, bounds.x0, bounds.y0, levels, useWorkers)
    }

    #static if Sample == f32
    {
        try inverse97(target, width, height, bounds.x0, bounds.y0, levels, useWorkers)
    }
}

private func reconstructPlane!{Sample}(samples: *Array!{Sample}, component: *const PacketComponent, bounds: Rect, coding: *const Coding, levels, precision: u32, useWorkers: bool)->OutputPlane fail
{
    samples.resize(cast(u64, bounds.width()) * bounds.height())
    let raster = samples.toSlice()
    try reconstructComponent!{Sample}(raster, component, bounds, coding, levels, useWorkers)
    #static if Sample == s32
    {
        return {precision: precision, samples53: raster}
    }
    else
    {
        return {precision: precision, samples97: raster}
    }
}

private func reconstructTile!{Sample, Alternate}(image: *Image, stream: *const Stream, index: u32, part: *const TileData, reduction: u32, useWorkers: bool) fail
{
    let tileBounds = stream.geometry.tileBounds(index)
    let bounds     = resolutionBounds(tileBounds, reduction)
    let width      = bounds.width()
    let height     = bounds.height()
    if not width or not height
    {
        return
    }

    let levels = stream.coding.levels - reduction
    let tile   = try readTilePackets(stream, index, part.payload(), levels, part.progression.toSlice())
    let count  = stream.channelCount
    var samples:         [4] Array!{Sample}
    var alternates:      [4] Array!{Alternate}
    var sources, planes: [4] OutputPlane
    for c in count
    {
        let source = stream.channels[c]
        let plane  = ref sources[source]
        if not plane.precision
        {
            let component = ref tile.components[source]
            let precision = stream.geometry.precisions[source]
            #static if Sample != Alternate
            {
                if stream.waveletOverrides & (1_u32 << source)
                {
                    deref plane = try reconstructPlane!{Alternate}(ref alternates[source], component, bounds, ref stream.codings[source],
                                                                   levels, precision, useWorkers)
                }
                else
                {
                    deref plane = try reconstructPlane!{Sample}(ref samples[source], component, bounds, ref stream.codings[source],
                                                                levels, precision, useWorkers)
                }
            }
            else
            {
                deref plane = try reconstructPlane!{Sample}(ref samples[source], component, bounds, ref stream.codings[source],
                                                            levels, precision, useWorkers)
            }
        }

        planes[c] = deref plane
    }

    let canvas = resolutionBounds(stream.geometry.canvas, reduction)
    let left   = bounds.x0 - canvas.x0
    let top    = bounds.y0 - canvas.y0
    if stream.palette.entries
    {
        try writeMappedTile(image, planes[until count], stream, left, top, width, height)
    }
    else
    {
        let reversible = stream.coding.reversible != ((stream.waveletOverrides & 1) != 0)
        let transform: OutputTransform = not stream.coding.multipleComponent ? .None :
                                         (reversible ? .Reversible : .Irreversible)
        try writeReconstructedTile(image, planes[until count], transform, left, top, width, height, useWorkers)
    }
}

private func reconstructPart(image: *Image, stream: *const Stream, index: u32, part: *const TileData, reduction: u32, useWorkers = false) fail
{
    if stream.waveletOverrides
    {
        if stream.coding.reversible
        {
            try reconstructTile!{s32, f32}(image, stream, index, part, reduction, useWorkers)
        }
        else
        {
            try reconstructTile!{f32, s32}(image, stream, index, part, reduction, useWorkers)
        }
    }
    else if stream.coding.reversible
    {
        try reconstructTile!{s32, s32}(image, stream, index, part, reduction, useWorkers)
    }
    else
    {
        try reconstructTile!{f32, f32}(image, stream, index, part, reduction, useWorkers)
    }
}

internal struct TileData
{
    first:          [..] const u8 = ""
    joined:         Array!{u8}
    progression:    Array!{PocHeader}
    seen, expected: u32
}

internal impl TileData
{
    mtd const payload()->[..] const u8
    {
        return .joined.count ? .joined.toSlice() : .first
    }

    mtd append(part: *const TilePart) fail
    {
        if part.number != .seen or
           (.expected and part.number >= .expected) or
           (part.total and .expected and part.total != .expected)
        {
            fail InvalidFormatError{"JPEG 2000 tile parts are out of sequence"}
        }

        if part.progression.count
        {
            if .seen and .progression.isEmpty()
            {
                fail InvalidFormatError{"JPEG 2000 tile progression is missing from its first tile part"}
            }

            .progression.add({.payload().count, part.progression})
        }

        if part.total
        {
            .expected = part.total
        }

        if not .seen
        {
            .first = part.data
        }
        else if part.data.count
        {
            if not .joined.count
            {
                .joined.add(.first)
            }

            .joined.add(part.data)
        }

        .seen += 1
    }
}

internal func readTileParts(stream: *const Stream)->Array!{TileData} fail
{
    var input = Cursor{stream.bytes, stream.tilesOffset}
    let count = stream.geometry.tilesX * stream.geometry.tilesY
    var tiles: Array!{TileData}
    tiles.resize(count)
    while true
    {
        let start = input.offset
        if (try input.marker()) == 0xFFD9
        {
            break
        }

        input.offset = start
        let part = try readTilePart(ref input, stream)
        try tiles[part.index].append(ref part)
    }

    if input.remaining()
    {
        fail InvalidFormatError{"JPEG 2000 codestream has data after its end marker"}
    }

    for ref tile in tiles
    {
        if not tile.payload().count or (tile.expected and tile.expected != tile.seen)
        {
            fail InvalidFormatError{"JPEG 2000 tile parts are missing or empty"}
        }
    }

    return #move tiles
}

private struct TileWork
{
    image:     *Image
    stream:    *const Stream
    parts:     [..] const TileData
    reduction: u32
}

private func reconstructTileLane(work: *TileWork, lane, lanes: u32) fail
{
    var index = cast(u64, lane)
    while index < work.parts.count
    {
        try reconstructPart(work.image, work.stream, cast(u32, index), ref work.parts[index], work.reduction, work.parts.count == 1)
        index += lanes
    }
}

private func reconstructTiles(image: *Image, stream: *const Stream, parts: [..] const TileData, reduction: u32) fail
{
    const MinParallelPixels = 2_000_000_u64
    const MaxWorkers        = 16_u64
    const ScratchBudget     = 128_u64 * 1024 * 1024

    let canvas     = stream.geometry.canvas
    let pixels     = cast(u64, canvas.width()) * canvas.height()
    let tilePixels = cast(u64, Math.min(canvas.width(), stream.geometry.tileWidth)) *
                     Math.min(canvas.height(), stream.geometry.tileHeight)

    // Each worker owns the component planes and the wavelet's scratch for one tile at a time.
    let bytesPerTilePixel = stream.geometry.count * 4 + 8
    let budgetWorkers     = (ScratchBudget / bytesPerTilePixel) / tilePixels
    let workers           = Math.min(Math.min(cast(u64, Swag.workerCount()) + 1, MaxWorkers),
                                     Math.min(parts.count, budgetWorkers))
    let distribute = not reduction and pixels >= MinParallelPixels

    // The tiles are disjoint rectangles in the already allocated output.
    var work = TileWork{image, stream, parts, reduction}
    try runOrderedLanes(ref work, distribute ? tileLanes(workers) : 1_u32, ref reconstructTileLane)
}

// Tiles use workers only when the calling thread allocates from the shared heap.
private func tileLanes(workers: u64)->u32
{
    return Memory.workerAllocator() ? cast(u32, Math.max(workers, 1)) : 1_u32
}

private struct SyccTileWork!{Sample}
{
    stream:       *const Stream
    parts:        [..] const TileData
    planes:       [..] const SyccPlane
    destinations: [4] maybe [*] Sample
    reduction:    u32
}

private func reconstructSyccTile!{Sample}(work: *const SyccTileWork!{Sample}, index, reduction: u32, scratch: *Array!{Sample}) fail
{
    let stream   = work.stream
    let geometry = ref stream.geometry
    let levels   = stream.coding.levels - reduction
    let part     = ref work.parts[index]
    let tile     = try readTilePackets(stream, index, part.payload(), levels, part.progression.toSlice())
    for ref plane, channel in work.planes
    {
        let component = stream.channels[channel]
        let bounds    = resolutionBounds(geometry.componentBounds(tile.bounds, component), reduction)
        let width     = bounds.width()
        let height    = bounds.height()
        if not width or not height
        {
            continue
        }

        let area   = cast(u64, width) * height
        let stride = cast(u64, plane.width)
        let left   = bounds.x0 - plane.x0
        let top    = bounds.y0 - plane.y0
        let target = (unwrap work.destinations[channel]) + cast(u64, top) * stride + left
        if work.parts.count == 1
        {
            // There are no tile borders to scatter, and the full plane starts zeroed.
            let contiguous = Swag.makeSlice(target, area)
            try reconstructComponent!{Sample}(contiguous, ref tile.components[component], bounds, ref stream.codings[component], levels, true)
            continue
        }

        scratch.count = 0
        scratch.resize(area)
        try reconstructComponent!{Sample}(scratch.toSlice(), ref tile.components[component], bounds, ref stream.codings[component], levels)
        let source = scratch.toSlice().buffer
        for y in height
        {
            Memory.copy(target + cast(u64, y) * stride, source + cast(u64, y) * width, cast(u64, width) * #sizeof(Sample))
        }
    }
}

private func reconstructSyccLane!{Sample}(work: *SyccTileWork!{Sample}, lane, lanes: u32) fail
{
    var scratch: Array!{Sample}
    var index = lane
    while index < work.parts.count
    {
        try reconstructSyccTile!{Sample}(work, index, work.reduction, ref scratch)
        index += lanes
    }
}

private func syccWorkers(stream: *const Stream, parts: u64, reduction: u32, residentBytes: u64)->u64
{
    const MinParallelPixels = 2_000_000_u64
    const MaxWorkers        = 16_u64
    const ScratchBudget     = 128_u64 * 1024 * 1024
    let canvas = stream.geometry.canvas
    let pixels = cast(u64, canvas.width()) * canvas.height()
    if reduction or pixels < MinParallelPixels or residentBytes >= ScratchBudget
    {
        return 1
    }

    let tilePixels = cast(u64, Math.min(canvas.width(), stream.geometry.tileWidth)) *
                     Math.min(canvas.height(), stream.geometry.tileHeight)

    // Each worker owns a single component raster and wavelet scratch. Keep those allocations
    // within the existing parallel budget after accounting for the shared full-color planes.
    let budgetWorkers = ((ScratchBudget - residentBytes) / 12) / tilePixels
    return Math.min(Math.min(cast(u64, Swag.workerCount()) + 1, MaxWorkers), Math.min(parts, budgetWorkers))
}

private func reconstructSycc!{Sample}(image: *Image, stream: *const Stream, parts: [..] const TileData, reduction: u32) fail
{
    // Chroma samples can straddle a tile boundary on the reference grid. Assemble the
    // component planes before color conversion so that subsampled tiles share those samples.
    let geometry = ref stream.geometry
    var samples:       [4] Array!{Sample}
    var planes:        [4] SyccPlane
    var destinations:  [4] maybe [*] Sample
    var residentBytes: u64
    for channel in geometry.count
    {
        let component = stream.channels[channel]
        let bounds    = resolutionBounds(geometry.componentBounds(geometry.canvas, component), reduction)
        let width     = bounds.width()
        let height    = bounds.height()
        let area      = cast(u64, width) * height
        if parts.count == 1
        {
            samples[channel].resize(area)
        }
        else
        {
            // Separate tile rasters supply every sample before color conversion begins.
            samples[channel].reserve(area)
            samples[channel].count = area
        }

        destinations[channel] = samples[channel].storage()
        residentBytes         += area * #sizeof(Sample)
        let plane = ref planes[channel]
        plane.x0     = bounds.x0
        plane.y0     = bounds.y0
        plane.width  = width
        plane.height = height
        plane.dx     = geometry.samplingX[component]
        plane.dy     = geometry.samplingY[component]
        plane.plane.precision = geometry.precisions[component]
        #static if Sample == s32
        {
            plane.plane.samples53 = samples[channel].toSlice()
        }
        else
        {
            plane.plane.samples97 = samples[channel].toSlice()
        }
    }

    // Ceilings applied to adjacent tile bounds give the same shared edge on every
    // component grid. Workers therefore fill disjoint rectangles in each shared plane.
    var work  = SyccTileWork!{Sample}{stream, parts, planes[until geometry.count], destinations, reduction}
    let lanes = tileLanes(syccWorkers(stream, parts.count, reduction, residentBytes))
    try runOrderedLanes(ref work, lanes, func(input, lane, lanes) fail => try reconstructSyccLane!{Sample}(input, lane, lanes))

    let canvas = resolutionBounds(geometry.canvas, reduction)
    try writeSyccImage(image, planes[until geometry.count], canvas.x0, canvas.y0)
}

private func decodeAtResolution(stream: *const Stream, options: DecodeOptions, reduction: u32)->Image fail
{
    let canvas = resolutionBounds(stream.geometry.canvas, reduction)
    let width  = canvas.width()
    let height = canvas.height()
    var planes: [4] OutputPlane
    for c in stream.channelCount
    {
        let column = stream.paletteColumns[c]
        planes[c].precision = column == DirectChannel ? stream.geometry.precisions[stream.channels[c]] :
                              stream.palette.precision[column]
    }

    let format = try outputFormat(planes[until stream.channelCount])
    if width > cast(u32, Swag.S32.Max) / (format.bitsPerPixel() / 8)
    {
        fail UnsupportedFormatError{"JPEG 2000 decoded row is too large"}
    }

    try options.checkImage(cast(s32, width), cast(s32, height), format)
    var image = Image.describe(cast(s32, width), cast(s32, height), format)
    if options.decodeMetadata and stream.icc.count
    {
        var profile: ImageMetadata
        profile.tag = "ICC"
        profile.value.add(stream.icc)
        image.metadata.add(#move profile)
    }

    if not options.decodePixels
    {
        return #move image
    }

    let parts = try readTileParts(stream)
    image.allocPixels()
    if stream.sycc
    {
        if stream.coding.reversible
        {
            try reconstructSycc!{s32}(ref image, stream, parts.toSlice(), reduction)
        }
        else
        {
            try reconstructSycc!{f32}(ref image, stream, parts.toSlice(), reduction)
        }
    }
    else
    {
        try reconstructTiles(ref image, stream, parts.toSlice(), reduction)
    }

    return #move image
}

// Decodes an embedded JPEG 2000 Part 1 codestream without copying its packet data.
// `properties` contains JP2 channel and color property boxes supplied by the container.
// `width` and `height` must match the codestream. Use `sycc` when the container declares
// full-range YCbCr with the JPEG 2000 sYCC color matrix instead of a `colr` property.
// A positive `preferredSide` selects a reduced native level, as in [[Pixel.Jp2.loadPreview]].
public func decodeCodestream(bytes, properties: [..] const u8, width, height: u32, options: DecodeOptions = {}, sycc = false, preferredSide = 0_u32)->Image fail
{
    let embedded  = EmbeddedHeader{width, height, properties, sycc}
    let stream    = try readStream(bytes, options, embedded: ref embedded)
    let reduction = preferredSide ? (try previewReduction(ref stream, preferredSide)) : 0_u32
    return try decodeAtResolution(ref stream, options, reduction)
}

// Decodes the four ink components of a JPEG 2000 image without converting colors.
//
// Accepts enumerated CMYK in a JP2 container or a raw codestream whose color space the
// caller specifies as CMYK. Width and height must match the codestream. The components
// must be unsigned eight-bit samples with full sampling. A Part 1 component transform
// applies to the first three ink planes.
// The returned bytes own tightly packed C, M, Y, K samples in bottom-up row order.
// The input is borrowed for the call and subject to the default [[Pixel.DecodeOptions]] limits.
public func decodeCmykSamples(bytes: [..] const u8, width, height: s32)->Array!{u8} fail
{
    const Options = DecodeOptions{decodeMetadata: false}
    let stream = try readStream(bytes, Options, cmyk: true)
    if width <= 0 or
       height <= 0 or
       stream.geometry.canvas.width() != cast(u32, width) or
       stream.geometry.canvas.height() != cast(u32, height)
    {
        fail InvalidFormatError{"JPEG 2000 dimensions do not match the expected CMYK image"}
    }

    // The four-channel packer preserves the ink components before ownership transfers to the caller.
    var packed = #move try decodeAtResolution(ref stream, Options, 0)
    return #move packed.pixels
}

private func reconstructSampledColors!{Sample}(stream: *const Stream, part: *const TileData)->Array!{u8} fail
{
    let geometry = ref stream.geometry
    let canvas   = geometry.canvas
    let width    = canvas.width()
    let height   = canvas.height()
    let channels = geometry.count
    let levels   = stream.coding.levels
    let tile     = try readTilePackets(stream, 0, part.payload(), levels, part.progression.toSlice())
    const Scale = OutputScale{128, 255, 255}
    var result: Array!{u8}
    result.reserve(cast(u64, width) * height * channels)
    result.count = cast(u64, width) * height * channels
    var samples: Array!{Sample}
    for c in channels
    {
        let bounds = geometry.componentBounds(canvas, c)
        samples.count = 0
        samples.resize(cast(u64, bounds.width()) * bounds.height())
        try reconstructComponent!{Sample}(samples.toSlice(), ref tile.components[c], bounds, ref stream.codings[c], levels, true)
        let dx = geometry.samplingX[c]
        let dy = geometry.samplingY[c]
        for y in height
        {
            // A nonzero canvas origin may leave a leading pixel before the first stored
            // sample. Extend the nearest edge sample on the component's reference grid.
            let sourceY = Math.max(bounds.y0, (canvas.y0 + y) / dy) - bounds.y0
            let source  = samples.toSlice().buffer + cast(u64, sourceY) * bounds.width()
            var target  = result.storage() + cast(u64, height - 1 - y) * width * channels + c
            for x in width
            {
                let sourceX = Math.max(bounds.x0, (canvas.x0 + x) / dx) - bounds.x0
                #static if Sample == s32
                {
                    target[0] = cast(u8, Scale.packed(source[sourceX]))
                }
                else
                {
                    target[0] = cast(u8, try Scale.packedReal(source[sourceX]))
                }

                target += channels
            }
        }
    }

    return #move result
}

private func decodeIndependentSamples(bytes: [..] const u8, width, height: s32, components: u32, subsampledOnly: bool)->Array!{u8} fail
{
    const Options = DecodeOptions{decodeMetadata: false, maxPixels: 16_777_216}
    if components < 1 or components > 5
    {
        fail UnsupportedFormatError{"JPEG 2000 independent colors need one to five components"}
    }

    if bytes.count < 2 or bytes[0] != 0xFF or bytes[1] != 0x4F
    {
        return {}
    }

    if subsampledOnly and not try rawSubsampling(bytes)
    {
        return {}
    }

    let stream = try readStream(bytes, Options, directComponents: components)
    let canvas = stream.geometry.canvas
    if width <= 0 or
       height <= 0 or
       canvas.width() != cast(u32, width) or
       canvas.height() != cast(u32, height)
    {
        fail InvalidFormatError{"JPEG 2000 dimensions do not match the sampled image"}
    }

    try Options.checkImage(width, height, PixelFormat.RGB8)
    let parts = try readTileParts(ref stream)
    if stream.coding.reversible
    {
        return try reconstructSampledColors!{s32}(ref stream, ref parts[0])
    }

    return try reconstructSampledColors!{f32}(ref stream, ref parts[0])
}

// Decodes the independent color components of a raw JPEG 2000 codestream.
//
// Returns an empty array for containers. The image must match `width`, `height`, and
// `components`, and is limited to 16,777,216 pixels. Supports one tile with one to five
// independent, unsigned eight-bit components and common wavelet settings. Each component
// may step by one or two pixels per reference grid axis. The result owns interleaved
// bottom-up samples in codestream order. The caller supplies the color space and any tint
// transformation.
public func decodeIndependentComponents(bytes: [..] const u8, width, height: s32, components: u32)->Array!{u8} fail
{
    return try decodeIndependentSamples(bytes, width, height, components, false)
}

// Decodes independent color components when a raw JPEG 2000 codestream uses subsampling.
//
// Returns an empty array for containers and full-sampling codestreams. The image must
// match `width`, `height`, and `components`, and is limited to 16,777,216 pixels. Supports
// one tile with one to five independent, unsigned eight-bit components and common wavelet
// settings. Each component may step by one or two pixels per reference grid axis. The
// result owns interleaved bottom-up samples in codestream order. The caller supplies the
// color space and any tint transformation.
public func decodeSubsampledComponents(bytes: [..] const u8, width, height: s32, components: u32)->Array!{u8} fail
{
    return try decodeIndependentSamples(bytes, width, height, components, true)
}

// Decodes a smaller native JPEG 2000 resolution from borrowed encoded bytes.
//
// Uses the smallest native level that supplies at least `minimumWidth` by `minimumHeight`.
// The encoded source must match `width` and `height`. Returns an empty image when the
// dimensions, number of levels, or color layout exclude a preview. This overload covers
// opaque, unsigned eight-bit grayscale, RGB and sYCC at the origin.
// Set [[Pixel.DecodeOptions.decodePixels]] to false to obtain the selected dimensions and
// pixel format without reconstructing the pixels.
public func loadPreview(bytes: [..] const u8, width, height: s32, minimumWidth, minimumHeight: u32, options: DecodeOptions = {})->Image fail
{
    let stream = try readStream(bytes, options)
    let canvas = stream.geometry.canvas
    if width <= 0 or
       height <= 0 or
       not minimumWidth or
       not minimumHeight or
       canvas.x0 != 0 or
       canvas.y0 != 0 or
       canvas.width() != cast(u32, width) or
       canvas.height() != cast(u32, height) or
       stream.icc.count or
       stream.palette.entries or
       (stream.channelCount != 1 and stream.channelCount != 3) or
       stream.channelCount != stream.geometry.count
    {
        return {}
    }

    for component in stream.geometry.count
    {
        if stream.geometry.precisions[component] != 8 or stream.geometry.signedSamples[component]
        {
            return {}
        }
    }

    let format = stream.channelCount == 1 ? PixelFormat.Gray8 : PixelFormat.RGB8
    if width > Swag.S32.Max / cast(s32, format.channels())
    {
        return {}
    }

    try options.checkImage(width, height, format)

    var reduction: u32
    var levelWidth  = cast(u32, width) / 2
    var levelHeight = cast(u32, height) / 2
    while reduction < stream.coding.levels and levelWidth >= minimumWidth and levelHeight >= minimumHeight
    {
        reduction   += 1
        levelWidth  /= 2
        levelHeight /= 2
    }

    if not reduction
    {
        return {}
    }

    return try decodeAtResolution(ref stream, options, reduction)
}

// Reports whether the file extension selects a JPEG 2000 decoder.
public func matchesFileName(fileName: string)->bool => DecoderFormat.matches(fileName)

// Reads a reduced JPEG 2000 resolution level using the complete image area.
//
// Chooses the first level whose longer side fits `preferredSide`. If every
// smaller level exceeds that size, returns the smallest one. Fails when the
// full image already fits or there is no smaller resolution in the codestream.
public func loadPreview(fileName: string, preferredSide: u32, options: DecodeOptions = {})->Image fail
{
    if not preferredSide
    {
        fail BadParameterError{"JPEG 2000 preview side must be positive"}
    }

    if not matchesFileName(fileName)
    {
        fail UnsupportedFormatError{"no matching JPEG 2000 decoder"}
    }

    var file = try File.MappedFile.open(fileName)
    let size = try file.size()
    if options.maxInputBytes and size > options.maxInputBytes
    {
        fail UnsupportedFormatError{"JPEG 2000 exceeds the encoded byte limit"}
    }

    let region = try file.map(0, size)
    let stream = try readStream(region.bytes(), options)
    return try decodeAtResolution(ref stream, options, try previewReduction(ref stream, preferredSide))
}

private func previewReduction(stream: *const Stream, preferredSide: u32)->u32 fail
{
    var reduction: u32
    var bounds = stream.geometry.canvas
    while Math.max(bounds.width(), bounds.height()) > preferredSide and reduction < stream.coding.levels
    {
        bounds = resolutionBounds(stream.geometry.canvas, reduction + 1)
        if not bounds.width() or not bounds.height()
        {
            break
        }

        reduction += 1
    }

    if not reduction
    {
        fail UnsupportedFormatError{"JPEG 2000 has no smaller resolution level for this preview"}
    }

    return reduction
}

// Decodes owned pixels from a JPEG 2000 file or codestream, enforcing the limits in `options`.
public func decode(bytes: [..] const u8, options: DecodeOptions = {})->Image fail =>
    try Image.decodeWith!{Decoder}(bytes, options)

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => DecoderFormat

    mtd impl decode(bytes: [..] const u8, options: DecodeOptions)->Image fail
    {
        let stream = try readStream(bytes, options)
        return try decodeAtResolution(ref stream, options, 0)
    }
}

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
    // Coefficients are in half units, and those of the background stay below two to the shift.
    let threshold = 2_s64 << shift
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
    #[Swag.View]
    block:    *const CodeBlock
    #[Swag.View]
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

// Runs a step whose lanes share a list of items, and reports the first failing item in file order.
internal func runOrderedLanes!{T}(work: *T, lanes: u32, step: func(*T, u32, u32) fail) fail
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

private func readHtBlock(job: CoefficientJob, verticalCausal: bool)->Jp2Tier1.HtBlock
{
    // Each cleanup pass codes the whole block again, so that only the last one with data counts.
    let block = job.block
    var last  = block.segments.count / 2 - 1
    while last and block.segments[last * 2].bytes.isEmpty()
    {
        last -= 1
    }

    let refinement = ref block.segments[last * 2 + 1]
    let planes     = block.bitPlanes - block.emptyPlanes - cast(u32, last)
    return {block.bounds.width(), block.bounds.height(), planes,
            job.band.quantization.magnitudeBits + job.roiShift,
            1 + (refinement.bytes.isEmpty() ? 0_u32 : refinement.passes),
            verticalCausal,
            block.segments[last * 2].bytes.toSlice(),
            refinement.bytes.toSlice()}
}

// The rectangle of the plane that the code block of `job` covers.
private func blockRect(job: CoefficientJob, width, height: u32)->Swag.Rect2 fail
{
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

    return {x, y, blockWidth, blockHeight}
}

// Decodes the coefficients of a code block in the scratch of a lane: in `buffer`, or in `wide` for samples above 16 bits.
#[Swag.Inline]
private func decodeCoefficients!{Sample}(style: u8, job: CoefficientJob, scratch: *CoefficientScratch) fail
{
    const Orientations: [4] Jp2Tier1.Orientation = [.LL, .HL, .LH, .HH]
    let block       = job.block
    let band        = job.band
    let blockWidth  = block.bounds.width()
    let blockHeight = block.bounds.height()
    #static if Sample == s64
    {
        if block.coder != .HighThroughput or job.roiShift
        {
            fail UnsupportedFormatError{"JPEG 2000 samples above 16 bits need high-throughput blocks without a region of interest"}
        }

        let source = readHtBlock(job, (style & 8) != 0)
        scratch.wide.resize(cast(u64, source.width) * source.height)
        try Jp2Tier1.decodeHtBlock!{s64}(scratch.wide.toSlice(), ref source)
    }
    else
    {
        let coefficients = scratch.buffer[until blockWidth * blockHeight]
        if block.coder == .HighThroughput
        {
            let source = readHtBlock(job, (style & 8) != 0)
            try Jp2Tier1.decodeHtBlock!{s32}(coefficients, ref source)
        }
        else
        {
            // Some encoders announce passes below the last bit plane, which hold nothing.
            var passes = 3 * block.bitPlanes - 2
            scratch.segments.clear()
            for ref segment in block.segments where passes
            {
                let used = Math.min(segment.passes, passes)
                scratch.segments.add({segment.bytes.toSlice(), used})
                passes -= used
            }

            try Jp2Tier1.decodeBlock(coefficients, blockWidth, blockHeight, Orientations[band.orientation], block.bitPlanes, style & 63, scratch.segments.toSlice())
        }

        if job.roiShift
        {
            undoMaximumShift(coefficients, job.roiShift)
        }
    }
}

// Stores the row `y` of the coefficients that the scratch holds in `output`, which has the width of the block.
#[Swag.Inline]
private func storeBlockRow!{Sample}(output: [..] Sample, y: u64, job: CoefficientJob, scratch: *CoefficientScratch) fail
{
    let width = cast(u32, output.count)
    let start = y * width
    #static if Sample == s64
    {
        let input = scratch.wide[start until start + width]
        for x in width
        {
            // The block decoder adds the midpoint in half units, including for negative coefficients.
            output[x] = input[x] / 2
        }
    }
    else
    {
        let coefficients = scratch.buffer[start until start + width]
        #static if Sample == s32
        {
            try storeQuantized53(output, width, coefficients, width, 1)
        }
        else
        {
            try storeQuantized97(output, width, coefficients, width, 1, job.band.quantization)
        }
    }
}

private func reconstructBlock!{Sample}(target: [..] Sample, width, height: u32, style: u8, job: CoefficientJob, scratch: *CoefficientScratch) fail
{
    if Swag.isCancelled()
    {
        fail DecodeCancelledError{"JPEG 2000 decoding was cancelled"}
    }

    let rect = try blockRect(job, width, height)
    try decodeCoefficients!{Sample}(style, job, scratch)
    for y in cast(u64, rect.height)
    {
        let first = (rect.top + y) * width + rect.left
        try storeBlockRow!{Sample}(target[first until first + rect.width], y, job, scratch)
    }
}

private func reconstructBlocks!{Sample}(target: [..] Sample, component: *const PacketComponent, width, height, levels: u32, style: u8, useWorkers: bool) fail
    where lends target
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
                for ref block in precinct.blocks where block.segments.count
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

    // Code blocks are independently entropy coded and occupy disjoint rectangles in their bands.
    var places: Array!{Swag.Rect2}
    var shared = distribute and jobs.count >= cast(u64, lanes) * 4
    if shared
    {
        for job in jobs
        {
            // The serial loop below reports a block that leaves the plane, after the blocks before it.
            var error: Swag.Error
            catch { places.add(try blockRect(job, width, height)) } into error
            {
                shared = false
            }
        }
    }

    if shared
    {
        var error: Swag.Error
        catch { try reconstructRuns!{Sample}(target, width, places.toSlice(), jobs.toSlice(), style, lanes) } into error
        {
            // Several lanes can fail. The serial loop stops at the item that a serial decoder reports.
            shared = false
        }

        if shared
        {
            return
        }

        for job in jobs
        {
            try reconstructBlock!{Sample}(target, width, height, style, job, ref scratch)
        }

        try error.raise()
        return
    }

    for job in jobs
    {
        try reconstructBlock!{Sample}(target, width, height, style, job, ref scratch)
    }
}

// Decodes the blocks of `jobs` in workers. `places` has the rectangle of the plane of each one.
private func reconstructRuns!{Sample}(target: [..] Sample, width: u32, places: [..] const Swag.Rect2, jobs: [..] const CoefficientJob, style: u8, lanes: u32) fail
    where lends target
{
    // The cost of a block follows its coded size, so that there are several runs for each worker.
    let rects = try Swag.rectsOf(target, width, places)
    var runs  = rects.runs(Math.min(cast(u64, lanes) * 8, jobs.count))
    var group: Swag.TaskGroup
    for _ in 0 until runs.count() - 1
    {
        let run = runs.take()
        group.spawn(func|run, jobs, style|() fail => try reconstructRun!{Sample}(run, jobs, style))
    }

    try reconstructRun!{Sample}(runs.take(), jobs, style)
    try group.join()
}

private func reconstructRun!{Sample}(run: Swag.RectRun!{Sample}, jobs: [..] const CoefficientJob, style: u8) fail
{
    var scratch: CoefficientScratch
    for i in run.count()
    {
        if Swag.isCancelled()
        {
            fail DecodeCancelledError{"JPEG 2000 decoding was cancelled"}
        }

        let job  = jobs[run.first() + i]
        let rect = run[i]
        try decodeCoefficients!{Sample}(style, job, ref scratch)
        for y in rect.count()
        {
            try storeBlockRow!{Sample}(rect[y], y, job, ref scratch)
        }
    }
}

internal func reconstructComponent!{Sample}(target: [..] Sample, component: *const PacketComponent, bounds: Rect, coding: *const Coding, levels: u32, useWorkers = false) fail
    where lends target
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

private func reconstructPlane!{Sample}(raster: [..] Sample, component: *const PacketComponent, bounds: Rect, coding: *const Coding, levels, precision: u32, useWorkers: bool)->OutputPlane fail
    where lends raster
{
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
    // Every component has the sampling of the image here.
    let geometry   = ref stream.geometry
    let parameters = part.parametersOf(stream)
    let bounds     = resolutionBounds(geometry.componentBounds(geometry.tileBounds(index), 0), reduction)
    let width      = bounds.width()
    let height     = bounds.height()
    if not width or not height
    {
        return
    }

    let tile  = try readTilePackets(stream, index, part, reduction)
    let count = stream.channelCount
    var samples:         [4] Array!{Sample}
    var alternates:      [4] Array!{Alternate}
    var sources, planes: [4] OutputPlane
    let area = cast(u64, width) * height
    for c in count
    {
        let source = stream.channels[c]
        #static if Sample != Alternate
        {
            if parameters.waveletOverrides & (1_u32 << source)
            {
                alternates[source].resize(area)
                continue
            }
        }

        samples[source].resize(area)
    }

    for c in count
    {
        let source = stream.channels[c]
        let plane  = ref sources[source]
        if not plane.precision
        {
            let component = ref tile.components[source]
            let precision = geometry.precisions[source]
            let coding    = ref parameters.codings[source]
            let levels    = coding.levels - reduction
            #static if Sample != Alternate
            {
                if parameters.waveletOverrides & (1_u32 << source)
                {
                    deref plane = try reconstructPlane!{Alternate}(alternates[source].toSlice(), component, bounds, coding, levels, precision, useWorkers)
                }
                else
                {
                    deref plane = try reconstructPlane!{Sample}(samples[source].toSlice(), component, bounds, coding, levels, precision, useWorkers)
                }
            }
            else
            {
                deref plane = try reconstructPlane!{Sample}(samples[source].toSlice(), component, bounds, coding, levels, precision, useWorkers)
            }
        }

        planes[c] = deref plane
    }

    let canvas = resolutionBounds(geometry.imageBounds(), reduction)
    let left   = bounds.x0 - canvas.x0
    let top    = bounds.y0 - canvas.y0
    if stream.palette.entries
    {
        try writeMappedTile(image, planes[until count], stream, left, top, width, height)
    }
    else
    {
        let reversible = parameters.codings[0].reversible
        let transform: OutputTransform = not parameters.coding.multipleComponent ? .None :
                                         (reversible ? .Reversible : .Irreversible)
        try writeReconstructedTile(image, planes[until count], transform, left, top, width, height, useWorkers)
    }
}

private func reconstructPart(image: *Image, stream: *const Stream, index: u32, part: *const TileData, reduction: u32, useWorkers = false) fail
{
    let parameters = part.parametersOf(stream)
    if parameters.waveletOverrides
    {
        if parameters.coding.reversible
        {
            try reconstructTile!{s32, f32}(image, stream, index, part, reduction, useWorkers)
        }
        else
        {
            try reconstructTile!{f32, s32}(image, stream, index, part, reduction, useWorkers)
        }
    }
    else if parameters.coding.reversible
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
    first:            [..] const u8 = ""
    joined:           Array!{u8}
    progression:      Array!{PocHeader}
    seen, expected:   u32
    hasParameters:    bool     // The tile header replaces some parameters of the main one.
    parameters:       Parameters
    hasPacketHeaders: bool     // Packet headers are in `packetHeaders` instead of the payload.
    packetHeaders:    Array!{u8}
}

internal impl TileData
{
    mtd const payload()->[..] const u8
    {
        return .joined.count ? .joined.toSlice() : .first
    }

    mtd const parametersOf(stream: *const Stream)->*const Parameters
        where result from me or stream
    {
        return .hasParameters ? ref .parameters : ref stream.parameters
    }

    mtd append(part: *const TilePart, stream: *const Stream) fail
        where .first keeps part.data
        where ends .progression
    {
        // Some encoders count the parts from zero, so that the last number equals the count.
        let isExtra = part.total != 0 and part.number == part.total
        if part.number != .seen or
           (.expected and part.number >= .expected and not isExtra) or
           (part.total and .expected and part.total != .expected)
        {
            fail InvalidFormatError{"JPEG 2000 tile parts are out of sequence"}
        }

        if not part.parameters.isEmpty()
        {
            // Only the first tile part can replace the parameters. Some encoders repeat them later.
            var parameters = try part.parameters.resolve(.parametersOf(stream), stream.geometry.count)
            if .seen and not parameters.isSame(.parametersOf(stream))
            {
                fail InvalidFormatError{"JPEG 2000 coding parameters are missing from the first tile part"}
            }

            .parameters    = #move parameters
            .hasParameters = true
        }

        if .seen and .hasPacketHeaders != part.hasPacketHeaders
        {
            fail UnsupportedFormatError{"JPEG 2000 tile packs the packet headers of some tile parts only"}
        }

        if part.progression.count
        {
            if .seen and .progression.isEmpty()
            {
                fail InvalidFormatError{"JPEG 2000 tile progression is missing from its first tile part"}
            }

            let offset = part.hasPacketHeaders ? .packetHeaders.count : .payload().count
            .progression.add({offset, part.progression})
        }

        if part.total
        {
            .expected = part.total + (isExtra ? 1_u32 : 0_u32)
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

        .hasPacketHeaders = part.hasPacketHeaders
        .packetHeaders.add(part.packetHeaders.toSlice())
        .seen += 1
    }
}

internal func readTileParts(stream: *const Stream)->Array!{TileData} fail
{
    var input = Cursor{stream.bytes, stream.tilesOffset}
    let count = stream.geometry.tilesX * stream.geometry.tilesY
    var tiles: Array!{TileData}
    tiles.resize(count)

    // The main header holds one run of packet headers per tile part, in the order of the file.
    var packetHeaders = Cursor{stream.packetHeaders.toSlice()}
    while input.isAtTilePart()
    {
        var part = try readTilePart(ref input, stream)
        if stream.hasPacketHeaders
        {
            if part.hasPacketHeaders
            {
                fail InvalidFormatError{"JPEG 2000 packet headers are in both the main and tile headers"}
            }

            let size = try packetHeaders.long()
            part.hasPacketHeaders = true
            part.packetHeaders.add(try packetHeaders.take(size))
        }

        try tiles[part.index].append(ref part, stream)
    }

    for ref tile in tiles
    {
        if not tile.seen or (tile.expected and tile.expected != tile.seen)
        {
            fail InvalidFormatError{"JPEG 2000 tile parts are missing or empty"}
        }
    }

    return #move tiles
}

private struct TileWork
{
    #[Swag.View]
    image:     *Image
    #[Swag.View]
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
    #[Swag.View]
    stream:       *const Stream
    parts:        [..] const TileData
    planes:       [..] const SyccPlane
    #[Swag.View]
    destinations: [4] [..] Sample
    reduction:    u32
}

private func reconstructSyccTile!{Sample}(work: *const SyccTileWork!{Sample}, index, reduction: u32, scratch: *Array!{Sample}) fail
{
    let stream     = work.stream
    let geometry   = ref stream.geometry
    let part       = ref work.parts[index]
    let parameters = part.parametersOf(stream)
    let tile       = try readTilePackets(stream, index, part, reduction)
    for ref plane, channel in work.planes
    {
        let component = stream.channels[channel]
        let coding    = parameters.codings[component]
        let levels    = coding.levels - reduction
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
        let first  = cast(u64, top) * stride + left
        let target = work.destinations[channel]
        if work.parts.count == 1
        {
            // There are no tile borders to scatter, and the full plane starts zeroed.
            let contiguous = target[first until first + area]
            try reconstructComponent!{Sample}(contiguous, ref tile.components[component], bounds, ref coding, levels, true)
            continue
        }

        scratch.clear()
        scratch.resize(area)
        try reconstructComponent!{Sample}(scratch.toSlice(), ref tile.components[component], bounds, ref coding, levels)
        let source = scratch.toSlice()
        for y in cast(u64, height)
        {
            let row = first + y * stride
            Slice.copy(target[row until row + width], source[y * width until (y + 1) * width])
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
    var samples: [4] Array!{Sample}
    var planes:  [4] SyccPlane
    var residentBytes: u64
    for channel in geometry.count
    {
        let component = stream.channels[channel]
        let bounds    = resolutionBounds(geometry.componentBounds(geometry.canvas, component), reduction)
        let width     = bounds.width()
        let height    = bounds.height()
        let area      = cast(u64, width) * height

        // Separate tile rasters supply every sample before color conversion begins.
        samples[channel].resize(area)
        residentBytes += area * #sizeof(Sample)
    }

    // No raster changes its size from here, so that views of all of them can be kept.
    let destinations: [4] [..] Sample = [samples[0].toSlice(), samples[1].toSlice(), samples[2].toSlice(), samples[3].toSlice()]
    for channel in geometry.count
    {
        let component = stream.channels[channel]
        let bounds    = resolutionBounds(geometry.componentBounds(geometry.canvas, component), reduction)
        let plane     = ref planes[channel]
        plane.x0     = bounds.x0
        plane.y0     = bounds.y0
        plane.width  = bounds.width()
        plane.height = bounds.height()
        plane.dx     = geometry.samplingX[component] / geometry.stepX
        plane.dy     = geometry.samplingY[component] / geometry.stepY
        plane.plane.precision = geometry.precisions[component]
        #static if Sample == s32
        {
            plane.plane.samples53 = destinations[channel]
        }
        else
        {
            plane.plane.samples97 = destinations[channel]
        }
    }

    // Ceilings applied to adjacent tile bounds give the same shared edge on every
    // component grid. Workers therefore fill disjoint rectangles in each shared plane.
    var work  = SyccTileWork!{Sample}{stream, parts, planes[until geometry.count], destinations, reduction}
    let lanes = tileLanes(syccWorkers(stream, parts.count, reduction, residentBytes))
    try runOrderedLanes(ref work, lanes, func(input, lane, lanes) fail => try reconstructSyccLane!{Sample}(input, lane, lanes))

    let canvas = resolutionBounds(geometry.imageBounds(), reduction)
    try writeSyccImage(image, planes[until geometry.count], canvas.x0, canvas.y0)
}

// Whether every luma, chroma and alpha plane has a sampling that color conversion reads directly.
internal func hasSyccSampling(stream: *const Stream)->bool
{
    let geometry = ref stream.geometry
    var steps: [4][2] u32
    for channel in stream.channelCount
    {
        let component = stream.channels[channel]
        steps[channel] = [geometry.samplingX[component] / geometry.stepX, geometry.samplingY[component] / geometry.stepY]
    }

    let chroma = steps[1]
    return steps[0] == [1, 1] and
           steps[2] == chroma and
           chroma[0] <= 2 and
           chroma[1] <= chroma[0] and
           (stream.channelCount < 4 or steps[3] == [1, 1])
}

private func hasSharedWavelet(stream: *const Stream, tiles: [..] const TileData)->bool
{
    for ref tile in tiles
    {
        let parameters = tile.parametersOf(stream)
        if parameters.waveletOverrides or parameters.coding.reversible != stream.coding.reversible
        {
            return false
        }
    }

    return true
}

private func decodeAtResolution(stream: *const Stream, options: DecodeOptions, reduction: u32)->Image fail
{
    let canvas = resolutionBounds(stream.geometry.imageBounds(), reduction)
    let width  = canvas.width()
    let height = canvas.height()
    var planes: [4] OutputPlane
    for c in stream.channelCount
    {
        planes[c].precision = stream.precisionOf(c)
    }

    let samples = try outputFormat(planes[until stream.channelCount])
    let format  = displayFormat(samples, stream.colors)
    if width > cast(u32, Swag.S32.Max) / (samples.bitsPerPixel() / 8)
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

    if samples != format
    {
        // The components have more channels than their colors.
        var metadata = #move image.metadata
        image = Image.describe(cast(s32, width), cast(s32, height), samples)
        image.metadata = #move metadata
    }

    let parts = try readTileParts(stream)
    for ref part in parts where part.hasParameters
    {
        try checkColorTransform(stream, ref part.parameters)
    }

    image.allocPixels()
    if stream.sycc and hasSyccSampling(stream) and hasSharedWavelet(stream, parts.toSlice())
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
    else if stream.sycc or stream.geometry.isSubsampled()
    {
        try reconstructSampled(ref image, stream, parts.toSlice(), reduction)
    }
    else
    {
        try reconstructTiles(ref image, stream, parts.toSlice(), reduction)
    }

    convertColors(ref image, stream)
    return #move image
}

// Decodes an embedded JPEG 2000 Part 1 codestream without copying its packet data.
// `properties` contains JP2 channel and color property boxes supplied by the container.
// `width` and `height` must match the codestream. Use `sycc` when the container declares
// full-range YCbCr with the JPEG 2000 sYCC color matrix instead of a `colr` property.
// A positive `preferredSide` selects a reduced native level, as in [[Pixel.Jp2.loadPreview]].
public func decodeCodestream(bytes, properties: [..] const u8, width, height: u32, options: DecodeOptions = {}, sycc = false, preferredSide = 0_u32)->Image fail
    where waits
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
    where waits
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

private func writeSampledColor!{Sample}(target: [..] u8, samples: [..] const Sample, bounds: Rect, geometry: *const Geometry, component: u32) fail
{
    const Scale = OutputScale{128, 255, 255}
    let canvas   = geometry.canvas
    let width    = canvas.width()
    let height   = canvas.height()
    let channels = geometry.count
    let dx       = geometry.samplingX[component]
    let dy       = geometry.samplingY[component]
    for y in height
    {
        // A nonzero canvas origin may leave a leading pixel before the first stored
        // sample. Extend the nearest edge sample on the component's reference grid.
        let sourceY = Math.max(bounds.y0, (canvas.y0 + y) / dy) - bounds.y0
        let first   = cast(u64, sourceY) * bounds.width()
        let source  = samples[first until first + bounds.width()]
        var pixel   = cast(u64, height - 1 - y) * width * channels + component
        for x in width
        {
            let sourceX = Math.max(bounds.x0, (canvas.x0 + x) / dx) - bounds.x0
            #static if Sample == s32
            {
                target[pixel] = cast(u8, Scale.packed(source[sourceX]))
            }
            else
            {
                target[pixel] = cast(u8, try Scale.packedReal(source[sourceX]))
            }

            pixel += channels
        }
    }
}

private func reconstructSampledColors(stream: *const Stream, part: *const TileData)->Array!{u8} fail
{
    let geometry   = ref stream.geometry
    let canvas     = geometry.canvas
    let parameters = part.parametersOf(stream)
    if parameters.coding.multipleComponent
    {
        fail UnsupportedFormatError{"JPEG 2000 sampled colors need independent components"}
    }

    let tile = try readTilePackets(stream, 0, part, 0)
    var result: Array!{u8}
    result.resize(cast(u64, canvas.width()) * canvas.height() * geometry.count)
    var integers: Array!{s32}
    var reals:    Array!{f32}
    for c in geometry.count
    {
        let bounds    = geometry.componentBounds(canvas, c)
        let area      = cast(u64, bounds.width()) * bounds.height()
        let coding    = ref parameters.codings[c]
        let component = ref tile.components[c]
        if coding.reversible
        {
            integers.clear()
            integers.resize(area)
            try reconstructComponent!{s32}(integers.toSlice(), component, bounds, coding, coding.levels, true)
            try writeSampledColor!{s32}(result.toSlice(), integers.toSlice(), bounds, geometry, c)
        }
        else
        {
            reals.clear()
            reals.resize(area)
            try reconstructComponent!{f32}(reals.toSlice(), component, bounds, coding, coding.levels, true)
            try writeSampledColor!{f32}(result.toSlice(), reals.toSlice(), bounds, geometry, c)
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
    return try reconstructSampledColors(ref stream, ref parts[0])
}

// Decodes the independent color components of a raw JPEG 2000 codestream.
//
// Returns an empty array for containers. The image must match `width`, `height`, and
// `components`, and is limited to 16,777,216 pixels. Supports one tile with one to five
// independent, unsigned eight-bit components with their own wavelet settings. Each component
// may step by one or two pixels per reference grid axis. The result owns interleaved
// bottom-up samples in codestream order. The caller supplies the color space and any tint
// transformation.
public func decodeIndependentComponents(bytes: [..] const u8, width, height: s32, components: u32)->Array!{u8} fail
    where waits
{
    return try decodeIndependentSamples(bytes, width, height, components, false)
}

// Decodes independent color components when a raw JPEG 2000 codestream uses subsampling.
//
// Returns an empty array for containers and full-sampling codestreams. The image must
// match `width`, `height`, and `components`, and is limited to 16,777,216 pixels. Supports
// one tile with one to five independent, unsigned eight-bit components with their own wavelet
// settings. Each component may step by one or two pixels per reference grid axis. The
// result owns interleaved bottom-up samples in codestream order. The caller supplies the
// color space and any tint transformation.
public func decodeSubsampledComponents(bytes: [..] const u8, width, height: s32, components: u32)->Array!{u8} fail
    where waits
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
    where waits
{
    let stream = try readStream(bytes, options)
    let canvas = stream.geometry.canvas
    let levels = stream.minLevels()
    if width <= 0 or
       height <= 0 or
       stream.geometry.stepX != 1 or
       stream.geometry.stepY != 1 or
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
    while reduction < levels and levelWidth >= minimumWidth and levelHeight >= minimumHeight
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
    where waits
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
    var image  = try decodeAtResolution(ref stream, options.withoutDisplayColors(), try previewReduction(ref stream, preferredSide))
    options.finishColors(ref image)
    return #move image
}

private func previewReduction(stream: *const Stream, preferredSide: u32)->u32 fail
{
    var reduction: u32
    let image  = stream.geometry.imageBounds()
    let levels = stream.minLevels()
    var bounds = image
    while Math.max(bounds.width(), bounds.height()) > preferredSide and reduction < levels
    {
        bounds = resolutionBounds(image, reduction + 1)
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
public func decode(bytes: [..] const u8, options: DecodeOptions = {})->Image fail
    where waits =>
    try Image.decodeWith!{Decoder}(bytes, options)

internal impl IImageDecoder for Decoder
{
    mtd impl format()->ImageFormat => DecoderFormat

    mtd impl decode(bytes: [..] const u8, options: DecodeOptions)->Image fail
        where waits
    {
        let stream = try readStream(bytes, options)
        return try decodeAtResolution(ref stream, options, 0)
    }
}

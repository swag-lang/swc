//! JPEG XR frame reconstruction and tile scheduling.
#global namespace Jxr

using Swag, Core, Core.Errors

private struct FrameSteps
{
    color, alpha: TileSteps
}

// What the reconstruction of a macroblock needs once its entropy coding is read.
private struct DecodedMacroblock
{
    low:  LowMacroblock
    high: HighMacroblock
}

// The components of a frame, then its opacity.
private const PlaneCount   = 5
private const OpacityPlane = 4

// Where the macroblocks of a rectangle are written: in `pixels` when the frame has a projection, or else in its planes.
private struct TileOutput
{
    #[Swag.View]
    pixels: Swag.Tile!{u8}
    #[Swag.View]
    samples, lowpass: [PlaneCount] Swag.Tile!{s64}
}

private struct TileRect
{
    left, top, width, height: u64     // In macroblocks
}

// What the tiles of a frame give, for the workers that write them.
private struct FrameShape
{
    #[Swag.View]
    stream:        *const StreamHeader
    direct:        bool     // The pixels receive the samples, without a reconstructed plane
    projection:    SpatialProjection
    columns, rows: [PlaneCount] u32     // Blocks of a macroblock in each plane
}

// The storage that the tiles of a frame fill.
private struct FrameTarget
{
    #[Swag.View]
    pixels: [..] u8 = []
    planes: [PlaneCount] PlaneTarget
}

private struct PlaneTarget
{
    #[Swag.View]
    samples: [..] s64 = []
    #[Swag.View]
    lowpass: [..] s64 = []
}

// The rectangles of a target that separate workers fill.
#[Swag.NoCopy]
private struct TargetParts
{
    #[Swag.View]
    pixels: Swag.Rects!{u8}
    #[Swag.View]
    samples: [PlaneCount] Swag.Rects!{s64}
    #[Swag.View]
    lowpass: [PlaneCount] Swag.Rects!{s64}
}

private impl TargetParts
{
    // Returns what the tile of an index fills. The tiles are apart, so that several workers can fill theirs at the same time.
    mtd const at(index: u64)->TileOutput
        where result from me
    {
        return {
            .pixels[index],
            [.samples[0][index], .samples[1][index], .samples[2][index], .samples[3][index], .samples[4][index]],
            [.lowpass[0][index], .lowpass[1][index], .lowpass[2][index], .lowpass[3][index], .lowpass[4][index]]}
    }
}

private impl PlaneTarget
{
    // Returns the parts of `values` that `places` cover, which are empty when the frame has no such samples. A macroblock has `columns` by `rows` samples there.
    func split(values: [..] s64, places: [..] const TileRect, frameColumns, columns, rows: u32)->Swag.Rects!{s64} fail
        where result from values
    {
        var rects: Array!{Swag.Rect2}
        rects.reserve(places.count)
        for place in places
        {
            if not values.count
            {
                rects.add({0, 0, 0, 0})
                continue
            }

            rects.add({cast(u32, place.left) * columns, cast(u32, place.top) * rows, cast(u32, place.width) * columns, cast(u32, place.height) * rows})
        }

        return try Swag.rectsOf(values, cast(u64, frameColumns) * columns, rects.toSlice())
    }
}

private impl FrameTarget
{
    mtd const splitPixels(shape: *const FrameShape, places: [..] const TileRect)->Swag.Rects!{u8} fail
        where result from me
    {
        let stream = shape.stream
        let size   = shape.projection.pixelSize()
        var rects: Array!{Swag.Rect2}
        rects.reserve(places.count)
        for place in places
        {
            if not shape.direct
            {
                rects.add({0, 0, 0, 0})
                continue
            }

            // The padding of the last macroblocks is not a part of the picture.
            let left   = Math.min(place.left * 16, stream.width)
            let top    = Math.min(place.top * 16, stream.height)
            let right  = Math.min((place.left + place.width) * 16, stream.width)
            let bottom = Math.min((place.top + place.height) * 16, stream.height)
            rects.add({cast(u32, left * size), cast(u32, shape.projection.bottomUp ? stream.height - bottom : top), cast(u32, (right - left) * size), cast(u32, bottom - top)})
        }

        return try Swag.rectsOf(.pixels, stream.width * size, rects.toSlice())
    }

    mtd const splitSamples(shape: *const FrameShape, places: [..] const TileRect, plane: u64)->Swag.Rects!{s64} fail
        where result from me
            => try PlaneTarget.split(.planes[plane].samples, places, shape.stream.columns, shape.columns[plane] * 4, shape.rows[plane] * 4)

    mtd const splitLowpass(shape: *const FrameShape, places: [..] const TileRect, plane: u64)->Swag.Rects!{s64} fail
        where result from me
            => try PlaneTarget.split(.planes[plane].lowpass, places, shape.stream.columns, shape.columns[plane], shape.rows[plane])

    mtd const split(shape: *const FrameShape, places: [..] const TileRect)->TargetParts fail
        where result from me
    {
        return {
            try .splitPixels(shape, places),
            [try .splitSamples(shape, places, 0), try .splitSamples(shape, places, 1), try .splitSamples(shape, places, 2), try .splitSamples(shape, places, 3), try .splitSamples(shape, places, 4)],
            [try .splitLowpass(shape, places, 0), try .splitLowpass(shape, places, 1), try .splitLowpass(shape, places, 2), try .splitLowpass(shape, places, 3), try .splitLowpass(shape, places, 4)]}
    }
}

private impl FrameShape
{
    mtd const storePlane(output: *const TileOutput, index: u64, plane: *const PlaneHeader, steps: *const TileSteps, block: *const DecodedMacroblock, component, x, y: u64) fail
    {
        let target = PlaneTile{output.samples[index], output.lowpass[index], .columns[index], .rows[index]}
        let lows   = try steps.lowSamples(plane, ref block.low, component, target.columns, target.rows)
        target.write(x, y, ref lows, ref block.high.coefficients[component], block.high.active[component])
    }

    mtd const storeSpatial!{Channels: u32}(output: *const TileOutput, steps: *const FrameSteps, block: *const DecodedMacroblock, x, y: u64) fail
    {
        let stream  = .stream
        let visible = .isVisible(output, x, y)
        var samples: [Channels][256]s64
        for component in Channels
        {
            let lows = try steps.color.lowSamples(ref stream.primary, ref block.low, component, 4, 4)
            if visible
            {
                writeSpatialMacroblock(ref samples[component], ref lows, ref block.high.coefficients[component], block.high.active[component])
            }
        }

        if not visible
        {
            return
        }

        if .projection.wide
        {
            projectMacroblock!{u16, Channels}(stream, ref .projection, ref samples, output.pixels, x, y)
            return
        }

        #static if Channels == 1
        {
            if stream.depth == .Bilevel or stream.depth == .BilevelInverted
            {
                projectMacroblock!{u8, Channels, true}(stream, ref .projection, ref samples, output.pixels, x, y)
                return
            }
        }

        projectMacroblock!{u8, Channels}(stream, ref .projection, ref samples, output.pixels, x, y)
    }

    mtd const isVisible(output: *const TileOutput, x, y: u64)->bool => x * 16 * .projection.pixelSize() < output.pixels.width() and y * 16 < output.pixels.count()

    mtd const storeSpatialGrayAlpha(output: *const TileOutput, steps: *const FrameSteps, block, opacity: *const DecodedMacroblock, x, y: u64) fail
    {
        let stream    = .stream
        let grayLows  = try steps.color.lowSamples(ref stream.primary, ref block.low, 0, 4, 4)
        let alphaLows = try steps.alpha.lowSamples(ref stream.alpha, ref opacity.low, 0, 4, 4)
        if not .isVisible(output, x, y)
        {
            return
        }

        var graySamples, alphaSamples: [256]s64
        writeSpatialMacroblock(ref graySamples, ref grayLows, ref block.high.coefficients[0], block.high.active[0])
        writeSpatialMacroblock(ref alphaSamples, ref alphaLows, ref opacity.high.coefficients[0], opacity.high.active[0])
        if .projection.wide
        {
            projectGrayAlphaMacroblock!{u16}(stream, ref .projection, ref graySamples, ref alphaSamples, output.pixels, x, y)
        }
        else
        {
            projectGrayAlphaMacroblock!{u8}(stream, ref .projection, ref graySamples, ref alphaSamples, output.pixels, x, y)
        }
    }

    // Reconstructs the macroblock at `x` and `y`, counted from the output. `opacity` is read only when the stream has an alpha plane.
    mtd const store(output: *const TileOutput, steps: *const FrameSteps, block, opacity: *const DecodedMacroblock, x, y: u64) fail
    {
        let stream = .stream
        if .direct
        {
            if stream.alphaPlane
            {
                try .storeSpatialGrayAlpha(output, steps, block, opacity, x, y)
            }
            else if .projection.channels == 1
            {
                try .storeSpatial!{1}(output, steps, block, x, y)
            }
            else
            {
                try .storeSpatial!{3}(output, steps, block, x, y)
            }

            return
        }

        if stream.alphaPlane
        {
            try .storePlane(output, OpacityPlane, ref stream.alpha, ref steps.alpha, opacity, 0, x, y)
        }

        for component in retainedChannels(ref stream.primary)
        {
            try .storePlane(output, component, ref stream.primary, ref steps.color, block, component, x, y)
        }
    }
}

private const MacroblockBatch = 512_u64
private const BatchPart       = 32_u64     // Macroblocks of a row that one worker reconstructs

// A run of macroblocks in reading order. Workers reconstruct one batch while the next one is read.
private struct TileBatch
{
    blocks, opacity: Array!{DecodedMacroblock}
    first, count:    u64
}

private impl TileBatch
{
    mtd allocate(alphaPlane: bool)
        where ends .blocks
        where ends .opacity
    {
        .blocks.resize(MacroblockBatch)
        if alphaPlane
        {
            .opacity.resize(MacroblockBatch)
        }
    }
}

// Reads the entropy coding of a tile, which is sequential.
private struct TileReader
{
    #[Swag.View]
    stream: *const StreamHeader
    #[Swag.View]
    inputs: *const TileInputs
    #[Swag.View]
    color, alpha: *TileCoding
    #[Swag.View]
    steps: *const FrameSteps
    tile:  TileRect
}

private impl TileReader
{
    mtd const readBlock(block, opacity: *DecodedMacroblock, x, y: u64) fail
    {
        let stream = .stream
        try .color.decode(.inputs, ref stream.primary, ref .steps.color, ref block.low, ref block.high, x, y)
        if stream.alphaPlane
        {
            try .alpha.decode(.inputs, ref stream.alpha, ref .steps.alpha, ref opacity.low, ref opacity.high, x, y)
        }
    }

    // Reads the batch that starts with the macroblock `first`. After a failure, the batch has the macroblocks read before it.
    mtd const read(batch: *TileBatch, first: u64) fail
    {
        let width = .tile.width
        let count = Math.min(width * .tile.height - first, MacroblockBatch)
        batch.first = first
        batch.count = 0
        Slice.clear(batch.blocks.toSlice()[until count])
        if .stream.alphaPlane
        {
            Slice.clear(batch.opacity.toSlice()[until count])
        }

        for i in count
        {
            let block   = ref batch.blocks[i]
            let opacity = .stream.alphaPlane ? ref batch.opacity[i] : block
            try .readBlock(block, opacity, (first + i) % width, (first + i) / width)
            batch.count += 1
        }
    }

    // Reconstructs a batch on every worker.
    func store(target: *const FrameTarget, shape: *const FrameShape, steps: *const FrameSteps, tile: TileRect, batch: *const TileBatch) fail
        where lends batch
        where lends shape
        where lends steps
        where lends target
    {
        if not batch.count
        {
            return
        }

        let width = tile.width
        let end   = batch.first + batch.count
        var places: Array!{TileRect}
        var next  = batch.first
        while next < end
        {
            let x     = next % width
            let count = Math.min(BatchPart, width - x, end - next)
            places.add({tile.left + x, tile.top + next / width, count, 1})
            next += count
        }

        let parts = try target.split(shape, places.toSlice())
        let rects = ref parts
        let runs  = places.toSlice()
        let area  = ref tile
        try parallel for |rects, shape, steps, area, batch, runs| index in runs.count
        {
            let output = TileOutput{
                rects.pixels[index],
                [rects.samples[0][index], rects.samples[1][index], rects.samples[2][index], rects.samples[3][index], rects.samples[4][index]],
                [rects.lowpass[0][index], rects.lowpass[1][index], rects.lowpass[2][index], rects.lowpass[3][index], rects.lowpass[4][index]]}
            let place = runs[index]
            let start = (place.top - area.top) * area.width + place.left - area.left - batch.first
            for x in place.width
            {
                let block   = ref batch.blocks[start + x]
                let opacity = shape.stream.alphaPlane ? ref batch.opacity[start + x] : block
                try shape.store(ref output, steps, block, opacity, x, 0)
            }
        }
    }

    // Reads a batch while the workers reconstruct the one before.
    mtd const decodeBatches(target: *const FrameTarget, shape: *const FrameShape, steps: *const FrameSteps) fail
        where lends me
        where lends shape
        where lends steps
        where lends target
    {
        let tile  = .tile
        let total = tile.width * tile.height
        var ready, next: TileBatch
        ready.allocate(.stream.alphaPlane)
        next.allocate(.stream.alphaPlane)

        var first: u64
        var group: Swag.TaskGroup
        for
        {
            let reading = first < total
            if reading
            {
                let reader = me
                let batch  = ref next
                group.spawn(func|reader, batch, first|() fail
                {
                    try reader.read(batch, first)
                })
            }

            try store(target, shape, steps, tile, ref ready)
            if not reading
            {
                return
            }

            var error: Swag.Error
            catch { try group.join() } into error
            swap(ref ready, ref next)
            if error.value() != null
            {
                // An earlier macroblock that cannot be reconstructed is reported first.
                try store(target, shape, steps, tile, ref ready)
                try error.raise()
            }

            first += ready.count
        }
    }
}

// Decodes a tile into `output`, or into `target` with every worker when there is no output.
private func decodeTile(shape: *const FrameShape, target: maybe *const FrameTarget, index: u64, tile: TileRect, output: maybe *const TileOutput) fail
    where lends shape
    where lends target
{
    let stream   = shape.stream
    let packet   = index * (stream.frequency ? stream.primary.bands : 1)
    let withFlex = stream.primary.bands == 4 and (not stream.frequency or stream.offsets[packet + 3] != MissingPacket)
    var dcBits, lpBits, hpBits, flexBits: BitInput = {data: []}
    try startTile(stream, packet, ref dcBits)
    var trim: u32
    if stream.frequency
    {
        if stream.primary.bands > 1
        {
            try startTile(stream, packet + 1, ref lpBits)
        }

        if stream.primary.bands > 2
        {
            try startTile(stream, packet + 2, ref hpBits)
        }

        if withFlex
        {
            try startTile(stream, packet + 3, ref flexBits)
            if stream.trimFlexbits
            {
                trim = try flexBits.read(4)
            }
        }
    }
    else if stream.trimFlexbits
    {
        trim = try dcBits.read(4)
    }

    let inputs = TileInputs{
        dc: ref dcBits,
        low: stream.frequency ? ref lpBits : ref dcBits,
        high: stream.frequency ? ref hpBits : ref dcBits,
        flex: withFlex ? (stream.frequency ? ref flexBits : ref dcBits) : null,
        trim: trim}
    var colorState, alphaState: TileCoding
    var steps: FrameSteps
    try colorState.start(ref inputs, ref stream.primary, tile.width, ref steps.color)
    if stream.alphaPlane
    {
        try alphaState.start(ref inputs, ref stream.alpha, tile.width, ref steps.alpha)
    }

    let reader = TileReader{stream, ref inputs, ref colorState, ref alphaState, ref steps, tile}
    if target
    {
        try reader.decodeBatches(target, shape, ref steps)
    }
    else if output
    {
        for y in tile.height
        {
            for x in tile.width
            {
                var block: DecodedMacroblock
                if not stream.alphaPlane
                {
                    try reader.readBlock(ref block, ref block, x, y)
                    try shape.store(output, ref steps, ref block, ref block, x, y)
                    continue
                }

                var opacity: DecodedMacroblock
                try reader.readBlock(ref block, ref opacity, x, y)
                try shape.store(output, ref steps, ref block, ref opacity, x, y)
            }
        }
    }

    if dcBits.truncated or lpBits.truncated or hpBits.truncated or flexBits.truncated
    {
        fail InvalidFormatError{"JPEG XR tile ends inside an entropy-coded element"}
    }
}

private func decodeTiles(shape: *const FrameShape, target: *const FrameTarget) fail
    where lends shape
    where lends target
{
    const MinimumParallelPixels = 262144_u64
    let stream = shape.stream
    var tiles: Array!{TileRect}
    tiles.reserve(stream.tileWidths.count * stream.tileHeights.count)
    var y: u64
    for height in stream.tileHeights
    {
        var x: u64
        for width in stream.tileWidths
        {
            tiles.add({x, y, width, height})
            x += width
        }

        y += height
    }

    // Packet contexts and predictor rows belong to one tile. After all tiles have written
    // their disjoint rectangles, the frame reconstruction applies cross-tile overlap.
    let pixels    = cast(u64, stream.width) * stream.height
    let allocator = Swag.getContext().allocator
    let defaultAllocator: typeinfo = Swag.Allocator
    if pixels >= MinimumParallelPixels and
       Swag.workerCount() and
       tiles.count > 1 and
       allocator and
       Swag.kindOf(allocator) == defaultAllocator
    {
        let parts  = try target.split(shape, tiles.toSlice())
        let places = tiles.toSlice()
        let rects  = ref parts
        var error: Swag.Error
        catch
        {
            try parallel for |rects, shape, places| index in places.count
            {
                let output = TileOutput{
                    rects.pixels[index],
                    [rects.samples[0][index], rects.samples[1][index], rects.samples[2][index], rects.samples[3][index], rects.samples[4][index]],
                    [rects.lowpass[0][index], rects.lowpass[1][index], rects.lowpass[2][index], rects.lowpass[3][index], rects.lowpass[4][index]]}
                try decodeTile(shape, null, index, places[index], ref output)
            }
        } into error
        if error.value() == null
        {
            return
        }

        // Several tiles can fail. The first one of the file is reported, by the loop that follows.
    }

    for tile, index in tiles
    {
        if tile.width * tile.height >= MacroblockBatch
        {
            try decodeTile(shape, target, index, tile, null)
            continue
        }

        let parts  = try target.split(shape, [tile])
        let output = parts.at(0)
        try decodeTile(shape, null, index, tile, ref output)
    }
}

internal struct FrameSamples
{
    color: [4]Array!{s64}
    alpha: Array!{s64}
}

private func requireBoundedGrid(stream: *const StreamHeader) fail
{
    let count = cast(u64, stream.columns) * stream.rows
    if count > 524288
    {
        fail UnsupportedFormatError{"JPEG XR transform grid exceeds the pixel limit"}
    }
}

internal func projectSpatialFrame(stream: *const StreamHeader, output: [..]u8, channels: u8, bottomUp: bool) fail
    where lends output
    where lends stream
{
    try requireBoundedGrid(stream)
    let shape  = FrameShape{stream: stream, direct: true, projection: {channels, stream.depth == .Word, bottomUp}}
    let target = FrameTarget{pixels: output}
    try decodeTiles(ref shape, ref target)
}

private func planeTarget(plane: *ReconstructedPlane)->PlaneTarget
    where result from plane
{
    return {plane.samples.toSlice(), plane.lowpass.toSlice()}
}

internal func reconstructFrame(stream: *const StreamHeader)->FrameSamples fail
    where lends stream
{
    let channels = retainedChannels(ref stream.primary)
    if channels > 4
    {
        fail UnsupportedFormatError{"unsupported JPEG XR component count"}
    }

    try requireBoundedGrid(stream)
    var planes: [PlaneCount]ReconstructedPlane
    for component in channels
    {
        planes[component] = reconstructedPlane(stream, ref stream.primary, component)
    }

    if stream.alphaPlane
    {
        planes[OpacityPlane] = reconstructedPlane(stream, ref stream.alpha, 0)
    }

    var shape = FrameShape{stream: stream}
    for ref plane, index in planes
    {
        shape.columns[index] = plane.columns
        shape.rows[index]    = plane.rows
    }

    scope
    {
        var target: FrameTarget
        for ref plane, index in planes
        {
            target.planes[index] = planeTarget(plane)
        }

        try decodeTiles(ref shape, ref target)
    }

    var frame: FrameSamples
    for component in channels
    {
        planes[component].finish(stream)
        frame.color[component] = planes[component].takeSamples()
    }

    if stream.alphaPlane
    {
        planes[OpacityPlane].finish(stream)
        frame.alpha = planes[OpacityPlane].takeSamples()
    }

    return #move frame
}

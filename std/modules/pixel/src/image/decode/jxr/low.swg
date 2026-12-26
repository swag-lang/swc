//! Lowpass coding and reconstruction for grayscale and full-resolution components.
#global namespace Jxr

using Swag, Core, Core.Errors

internal struct LowContext
{
    levels:    RunLevels
    model:     CoefficientModel
    scan:      ScanOrder
    zeroCount: s32 = 1
    fullCount: s32 = 1
}

internal const ChromaOrder: [8]u8 = [0, 2, 1, 3, 4, 6, 5, 7]
internal const ChromaRemap: [7]u8 = [4, 2, 1, 3, 6, 5, 7]

private func readLowPattern(input: *BitInput, narrow: bool)->u32
{
    if not (input.entropyFlag())
    {
        return 0
    }

    if narrow
    {
        return input.entropyFlag() ? 2 + input.entropy(1) : 1_u32
    }

    let upper = input.entropy(2)
    if not upper
    {
        return 1
    }

    return upper * 2 + (input.entropy(1))
}

private func refineLow(input: *BitInput, value: s64, bits: u32)->s64
{
    let fraction = cast(s64, input.entropy(bits))
    if value > 0
    {
        return (value << bits) + fraction
    }

    if value < 0
    {
        return (value << bits) - fraction
    }

    return fraction and (input.entropyFlag()) ? -fraction : fraction
}

internal impl LowContext
{
    mtd reset()
    {
        .model.reset(1)
        .scan.reset(false)
    }

    mtd decode(input: *BitInput, plane: *const PlaneHeader, coefficients: *[4] [16] s64, reset, adapt: bool) fail
    {
        if reset
        {
            .scan.resetTotals()
        }

        let narrow        = subsampled(plane.model)
        let encodedPlanes = narrow ? 2_u32 : plane.channels
        let maximum       = narrow ? 3_u32 : 7_u32
        var pattern: u32
        if plane.model == .Yuv444 or narrow
        {
            if .zeroCount <= 0 or .fullCount < 0
            {
                let value = readLowPattern(input, narrow)
                pattern = .fullCount < .zeroCount ? maximum - value : value
            }
            else
            {
                pattern = input.entropy(encodedPlanes)
            }

            .zeroCount = Math.clamp(.zeroCount + (pattern == 0 ? -3 : 1), -8, 7)
            .fullCount = Math.clamp(.fullCount + (pattern == maximum ? -3 : 1), -8, 7)
        }
        else
        {
            for component in plane.channels
            {
                pattern |= (input.entropy(1)) << component
            }
        }

        var count: [2] u32
        for component in encodedPlanes
        {
            let group = component ? 1_u32 : 0_u32
            if narrow and component
            {
                let size  = plane.model == .Yuv420 ? 4_u32 : 8_u32
                let start = 16 - ((size - 1) * 2)
                if (pattern >> component) & 1
                {
                    var combined: [16]s64
                    count[1] = try .levels.decode!{false}(input, 1, start, null, ref combined)
                    for sample in size - 1
                    {
                        let idx = ChromaRemap[sample + (size == 4 ? 1 : 0)]
                        (deref coefficients)[1][idx] = combined[start + sample * 2]
                        (deref coefficients)[2][idx] = combined[start + sample * 2 + 1]
                    }
                }

                let bits = .model.bits[1]
                if bits
                {
                    for sample in 1 until size
                    {
                        let index = ChromaOrder[sample]
                        let u     = ref (deref coefficients)[1]
                        let v     = ref (deref coefficients)[2]
                        (deref u)[index] = refineLow(input, (deref u)[index], bits)
                        (deref v)[index] = refineLow(input, (deref v)[index], bits)
                    }
                }

                continue
            }

            var discarded: [16]s64
            let keep   = component < retainedChannels(plane)
            let output = keep ? ref (deref coefficients)[component] : ref discarded
            if (pattern >> component) & 1
            {
                let decoded = try .levels.decode!{true}(input, group, 1, ref .scan, output)
                count[group] += decoded
            }

            let bits = .model.bits[group]
            if bits
            {
                for column in 4
                {
                    for row in 4
                    {
                        let index = row * 4 + column
                        if index
                        {
                            (deref output)[index] = refineLow(input, (deref output)[index], bits)
                        }
                    }
                }
            }
        }

        .model.update(1, plane, count)
        if adapt
        {
            .levels.adapt()
        }
    }
}

internal struct LowMacroblock
{
    dc:           [16] s64
    coefficients: [4] [16] s64
    quant:        u8
}

internal func predictLow(block: *LowMacroblock, left, above: *const LowMacroblock, mode: DcPrediction, plane: *const PlaneHeader)
{
    let fromLeft  = mode == .Left and block.quant == left.quant
    let fromAbove = mode == .Above and block.quant == above.quant
    for component in retainedChannels(plane)
    {
        let destination = ref block.coefficients[component]
        if component and subsampled(plane.model)
        {
            if fromLeft
            {
                let source = ref left.coefficients[component]
                (deref destination)[2] += (deref source)[2]
                if plane.model == .Yuv422
                {
                    (deref destination)[4] += (deref source)[4]
                    (deref destination)[6] += (deref source)[6]
                }
            }
            else if plane.model == .Yuv422
            {
                if fromAbove
                {
                    let source = ref above.coefficients[component]
                    (deref destination)[4] += (deref source)[4]
                    (deref destination)[1] += (deref source)[5]
                }

                if mode == .Above
                {
                    (deref destination)[5] += (deref destination)[1]
                }
            }
            else if fromAbove
            {
                let source = ref above.coefficients[component]
                (deref destination)[1] += (deref source)[1]
            }
        }
        else if fromLeft or fromAbove
        {
            let source = fromLeft ? ref left.coefficients[component] : ref above.coefficients[component]
            let step   = fromLeft ? 4 : 1
            for offset in 1 until 4
            {
                let index = step * offset
                (deref destination)[index] += (deref source)[index]
            }
        }
    }
}

private struct TileInputs
{
    dc, low, high: *BitInput
    flex: maybe *BitInput = null
    trim: u32
}

private struct SpatialProjection
{
    output:         [*]u8
    channels:       u8
    wide, bottomUp: bool
}

#[Swag.Inline]
private func projectSample!{Sample}(value, round: s64, shift: u32)->Sample
{
    const Maximum = #sizeof(Sample) == 2 ? 65535_s64 : 255_s64
    const Offset  = (Maximum + 1) / 2
    return cast(Sample, Math.clamp(((value + round) >> shift) + Offset, 0_s64, Maximum))
}

private func projectMacroblock!{Sample, Channels: u32, Bilevel: bool = false}(stream: *const StreamHeader, target: *const SpatialProjection, pixels: *const ([Channels][256]s64), x, y: u64)
{
    const Round = #sizeof(Sample) == 2 or Bilevel ? 4_s64 : 3_s64
    let width    = cast(u64, stream.width)
    let height   = cast(u64, stream.height)
    let right    = Math.min(width - x, 16_u64)
    let bottom   = Math.min(height - y, 16_u64)
    let shift    = stream.primary.scaled ? 3_u32 : 0_u32
    let rounding = stream.primary.scaled ? Round : 0_s64
    let output   = cast([*]Sample, target.output)
    #static if Bilevel
    {
        let inverted = stream.depth == .BilevelInverted
    }

    #static if Channels == 3 and Sample == u8
    {
        let useVectors = width * height >= MinimumVectorPixels
    }

    for row in bottom
    {
        let line = y + row
        let dest = output + ((target.bottomUp ? height - 1 - line : line) * width + x) * Channels
        let luma = (deref pixels)[0].buffer + row * 16
        #static if Channels == 1
        {
            for col in right
            {
                #static if Bilevel
                {
                    let positive = ((luma[col] + rounding) >> shift) > 0
                    dest[col] = positive != inverted ? 255 : 0
                }
                else
                {
                    dest[col] = projectSample!{Sample}(luma[col], rounding, shift)
                }
            }
        }
        else
        {
            let first  = (deref pixels)[1].buffer + row * 16
            let second = (deref pixels)[2].buffer + row * 16
            var start: u64
            #static if Sample == u8
            {
                while useVectors and
                      start + 4 <= right and
                      projectFourRgb8(Swag.makeSlice(cast([*] u8, dest + start * 3), 12), Swag.makeSlice(luma + start, 4), Swag.makeSlice(first + start, 4), Swag.makeSlice(second + start, 4), stream.primary.scaled)
                {
                    start += 4
                }
            }

            for col in start until right
            {
                let c1    = first[col]
                let c2    = second[col]
                let green = luma[col] - ((-c1) >> 1)
                let red   = green - c1 - ((c2 + 1) >> 1)
                let pixel = dest + col * Channels
                pixel[0] = projectSample!{Sample}(red, rounding, shift)
                pixel[1] = projectSample!{Sample}(green, rounding, shift)
                pixel[2] = projectSample!{Sample}(red + c2, rounding, shift)
            }
        }
    }
}

private func projectGrayAlphaMacroblock!{Sample}(stream: *const StreamHeader, target: *const SpatialProjection, gray, opacity: *const ([256]s64), x, y: u64)
{
    let width  = cast(u64, stream.width)
    let height = cast(u64, stream.height)
    let right  = Math.min(width - x, 16_u64)
    let bottom = Math.min(height - y, 16_u64)
    let output = cast([*]Sample, target.output)
    let bias   = Sample == u8 and stream.alpha.scaled ? 1_s64 : 0_s64
    let vector = Sample == u8 or (not stream.primary.sampleShift and not stream.alpha.sampleShift)

    for row in bottom
    {
        let line  = y + row
        let dest  = output + ((target.bottomUp ? height - 1 - line : line) * width + x) * 4
        let first = row * 16
        var start: u64
        while vector and
              start + 4 <= right and
              projectFourGrayAlpha!{Sample}(Swag.makeSlice(cast([*] u8, dest + start * 4), 16 * #sizeof(Sample)), (deref gray)[first + start until first + start + 4], (deref opacity)[first + start until first + start + 4], stream.primary.scaled, stream.alpha.scaled, bias)
        {
            start += 4
        }

        for column in start until right
        {
            let index = first + column
            let pixel = dest + column * 4
            #static if Sample == u16
            {
                let value = sampleWord((deref gray)[index], stream.primary.sampleShift, stream.primary.scaled)
                let alpha = sampleWord((deref opacity)[index], stream.alpha.sampleShift, stream.alpha.scaled)
            }
            else
            {
                let value = sampleByte((deref gray)[index], stream.primary.scaled)
                let alpha = sampleByte((deref opacity)[index] + bias, stream.alpha.scaled)
            }

            pixel[0] = value
            pixel[1] = value
            pixel[2] = value
            pixel[3] = alpha
        }
    }
}

private struct TileCoding
{
    dc:       DcContext
    low:      LowContext
    high:     HighContext
    quant:    Quantization
    steps:    [3][16][4]s64
    edge:     LowMacroblock
    diagonal: LowMacroblock
    previous: Array!{LowMacroblock}
    masks:    Array!{[16]u32}
}

private impl TileCoding
{
    mtd start(inputs: *const TileInputs, plane: *const PlaneHeader, width: u64) fail
    {
        .previous.resize(width)
        if plane.bands > 2
        {
            .masks.resize(width)
        }

        .dc.reset()
        .low.reset()
        .high.reset()
        try readTileQuantizers(inputs.dc, plane, 0, ref .quant)
        if plane.bands > 1
        {
            try readTileQuantizers(inputs.low, plane, 1, ref .quant)
        }

        if plane.bands > 2
        {
            try readTileQuantizers(inputs.high, plane, 2, ref .quant)
        }

        for band in 3
        {
            // An omitted LP band consists entirely of zero coefficients.
            for index in Math.max(1_u8, .quant.counts[band])
            {
                for component in retainedChannels(plane)
                {
                    let shift = band == 2 or not component ? 1_u32 : 0_u32
                    .steps[band][index][component] = dequantizationStep(.quant.values[band][index][component], plane.scaled, shift)
                }
            }
        }
    }

    mtd decode(inputs: *const TileInputs, plane: *const PlaneHeader, block: *LowMacroblock, hp: *HighMacroblock, x, y: u64) fail
    {
        let withLow  = plane.bands > 1
        let withHigh = plane.bands > 2
        let prior    = x ? ref .previous[x - 1] : ref .edge
        let above    = y ? ref .previous[x] : ref .edge
        let diagonal = x and y ? ref .diagonal : ref .edge
        let reset    = (x & 15) == 0
        let adapt    = reset or x + 1 == .previous.count
        if withLow
        {
            block.quant = try readQpIndex(inputs.low, .quant.counts[1])
        }

        var highQp: u8
        if withHigh
        {
            highQp = .quant.inherits[2] ? block.quant : (try readQpIndex(inputs.high, .quant.counts[2]))
        }

        .dc.decode(inputs.dc, plane, ref block.dc, adapt)
        let choice = dcPredictor(ref prior.dc, ref above.dc, ref diagonal.dc, plane.model, x, y)
        applyDcPrediction(ref block.dc, ref prior.dc, ref above.dc, choice, plane)
        if withLow
        {
            try .low.decode(inputs.low, plane, ref block.coefficients, reset, adapt)
            predictLow(block, prior, above, choice, plane)
        }

        if withHigh
        {
            let hpLeft    = x ? ref .masks[x - 1] : null
            let hpAbove   = y ? ref .masks[x] : null
            let direction = highPredictor(ref block.coefficients, plane)
            let flex      = plane.bands == 4 ? inputs.flex : null
            .high.decodePattern(inputs.high, ref hp.pattern, hpLeft, hpAbove, plane)
            .masks[x] = hp.pattern
            try .high.decode(inputs.high, flex, plane, hp, direction, .steps[2][highQp], inputs.trim, reset, adapt)
        }

        if y
        {
            .diagonal = deref above
        }

        .previous[x] = deref block
    }

    #[Swag.Inline]
    mtd const lowSamples(plane: *const PlaneHeader, block: *const LowMacroblock, component: u64, columns, rows: u32)->[16]s64 fail
    {
        let quantDc = .steps[0][0][component]
        let quantLp = .steps[1][block.quant][component]
        let values  = ref block.coefficients[component]
        var coefficients: [16]s64
        coefficients[0] = try quantizeCoefficient(block.dc[component], quantDc)
        let count = columns * rows
        for coefficient in 1 until count
        {
            coefficients[coefficient] = try quantizeCoefficient((deref values)[coefficient], quantLp)
        }

        var lows = inverseLow(ref coefficients, columns, rows)
        if component and plane.scaled
        {
            for sample in count
            {
                lows[sample] *= 2
            }
        }

        return lows
    }

    mtd const store(plane: *const PlaneHeader, block: *const LowMacroblock, hp: *const HighMacroblock, samples: *[4]ReconstructedPlane, x, y: u64) fail
    {
        for component in retainedChannels(plane)
        {
            let dst  = ref (deref samples)[component]
            let lows = try .lowSamples(plane, block, component, dst.columns, dst.rows)
            dst.write(x, y, ref lows, ref hp.coefficients[component], hp.active[component])
        }
    }

    mtd const storeSpatial!{Channels: u32}(stream: *const StreamHeader, block: *const LowMacroblock, hp: *const HighMacroblock, target: *const SpatialProjection, x, y: u64) fail
    {
        let left    = x * 16
        let top     = y * 16
        let visible = left < stream.width and top < stream.height
        var samples: [Channels][256]s64
        for component in Channels
        {
            let lows = try .lowSamples(ref stream.primary, block, component, 4, 4)
            if visible
            {
                writeSpatialMacroblock(samples[component], 16, 4, 4, ref lows, ref hp.coefficients[component], hp.active[component])
            }
        }

        if not visible
        {
            return
        }

        if target.wide
        {
            projectMacroblock!{u16, Channels}(stream, target, ref samples, left, top)
        }
        else
        {
            #static if Channels == 1
            {
                if stream.depth == .Bilevel or stream.depth == .BilevelInverted
                {
                    projectMacroblock!{u8, Channels, true}(stream, target, ref samples, left, top)
                    return
                }
            }

            projectMacroblock!{u8, Channels}(stream, target, ref samples, left, top)
        }
    }
}

private func storeSpatialGrayAlpha(stream: *const StreamHeader, color, alpha: *const TileCoding, block, opacity: *const LowMacroblock, high, opacityHigh: *const HighMacroblock, target: *const SpatialProjection, x, y: u64) fail
{
    let grayLows  = try color.lowSamples(ref stream.primary, block, 0, 4, 4)
    let alphaLows = try alpha.lowSamples(ref stream.alpha, opacity, 0, 4, 4)
    let left      = x * 16
    let top       = y * 16
    if left >= stream.width or top >= stream.height
    {
        return
    }

    var graySamples, alphaSamples: [256]s64
    writeSpatialMacroblock(graySamples, 16, 4, 4, ref grayLows, ref high.coefficients[0], high.active[0])
    writeSpatialMacroblock(alphaSamples, 16, 4, 4, ref alphaLows, ref opacityHigh.coefficients[0], opacityHigh.active[0])
    if target.wide
    {
        projectGrayAlphaMacroblock!{u16}(stream, target, ref graySamples, ref alphaSamples, left, top)
    }
    else
    {
        projectGrayAlphaMacroblock!{u8}(stream, target, ref graySamples, ref alphaSamples, left, top)
    }
}

// What the reconstruction of a macroblock needs once its entropy coding is read.
private struct DecodedMacroblock
{
    low:  LowMacroblock
    high: HighMacroblock
}

private struct TileTarget
{
    stream:                 *const StreamHeader
    colorState, alphaState: *const TileCoding
    color, alpha:           *[4]ReconstructedPlane
    projection:             maybe *const SpatialProjection
    left, top, width:       u64
}

private impl TileTarget
{
    // `opacity` is read only when the stream has an alpha plane.
    mtd const store(block, opacity: *const DecodedMacroblock, x, y: u64) fail
    {
        let stream = .stream
        let column = .left + x
        let row    = .top + y
        if stream.alphaPlane
        {
            if .projection
            {
                try storeSpatialGrayAlpha(stream,
                                          .colorState,
                                          .alphaState,
                                          ref block.low,
                                          ref opacity.low,
                                          ref block.high,
                                          ref opacity.high,
                                          .projection,
                                          column,
                                          row)
                return
            }

            try .alphaState.store(ref stream.alpha, ref opacity.low, ref opacity.high, .alpha, column, row)
        }

        if .projection
        {
            let projection = .projection
            if projection.channels == 1
            {
                try .colorState.storeSpatial!{1}(stream, ref block.low, ref block.high, projection, column, row)
            }
            else
            {
                try .colorState.storeSpatial!{3}(stream, ref block.low, ref block.high, projection, column, row)
            }

            return
        }

        try .colorState.store(ref stream.primary, ref block.low, ref block.high, .color, column, row)
    }
}

private const MacroblockBatch = 512_u64

// A run of macroblocks in reading order. Workers reconstruct one batch while the next one is read.
private struct TileBatch
{
    blocks, opacity: Array!{DecodedMacroblock}
    first, count:    u64
}

private func storeBatchRange(target: *const TileTarget, batch: *const TileBatch, start, end: u64) fail
{
    let blocks  = batch.blocks.storage()
    let opacity = target.stream.alphaPlane ? batch.opacity.storage() : blocks
    for i in start until end
    {
        let position = batch.first + i
        try target.store(blocks + i, opacity + i, position % target.width, position / target.width)
    }
}

private func readBatch(inputs: *const TileInputs, stream: *const StreamHeader, color, alpha: *TileCoding, batch: *TileBatch, count, width: u64) fail
{
    let blocks  = batch.blocks.storage()
    let opacity = batch.opacity.storage()
    batch.count = 0
    for i in count
    {
        let x     = (batch.first + i) % width
        let y     = (batch.first + i) / width
        let block = blocks + i
        Memory.clear(block, #sizeof(DecodedMacroblock))
        try color.decode(inputs, ref stream.primary, ref block.low, ref block.high, x, y)
        if stream.alphaPlane
        {
            let other = opacity + i
            Memory.clear(other, #sizeof(DecodedMacroblock))
            try alpha.decode(inputs, ref stream.alpha, ref other.low, ref other.high, x, y)
        }

        batch.count += 1
    }
}

// The entropy coding of a tile is sequential, but each macroblock is reconstructed on its own.
private func decodeTileBatches(inputs: *const TileInputs, target: *const TileTarget, color, alpha: *TileCoding, height: u64) fail
{
    let stream = target.stream
    let total  = target.width * height
    let lanes  = Math.min(cast(u64, Swag.workerCount()) + 1, 16_u64)
    var batches: [2] TileBatch
    var jobs:    [2] Swag.TaskGroup
    for ref batch in batches
    {
        batch.blocks.reserve(MacroblockBatch)
        if stream.alphaPlane
        {
            batch.opacity.reserve(MacroblockBatch)
        }
    }

    var first, turn: u64
    while first < total
    {
        let batch = ref batches[turn]
        try jobs[turn].join()
        batch.first = first
        let count = Math.min(total - first, MacroblockBatch)
        var error: Swag.Error
        catch { try readBatch(inputs, stream, color, alpha, batch, count, target.width) } into error
        if error.value() != null
        {
            // An earlier macroblock that cannot be reconstructed is reported first.
            try jobs[1 - turn].join()
            try storeBatchRange(target, batch, 0, batch.count)
            try error.raise()
        }

        for lane in lanes
        {
            let start = count * lane / lanes
            let end   = count * (lane + 1) / lanes
            jobs[turn].spawn(func|target, batch, start, end|() fail
            {
                try storeBatchRange(target, batch, start, end)
            })
        }

        first += count
        turn  = 1 - turn
    }

    try jobs[turn].join()
    try jobs[1 - turn].join()
}

private func decodeLowTile(stream: *const StreamHeader, index, left, top, width, height: u64, color, alpha: *[4]ReconstructedPlane, projection: maybe *const SpatialProjection, useWorkers = false) fail
{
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
    try colorState.start(ref inputs, ref stream.primary, width)
    if stream.alphaPlane
    {
        try alphaState.start(ref inputs, ref stream.alpha, width)
    }

    let target = TileTarget{stream, ref colorState, ref alphaState, color, alpha, projection, left, top, width}
    if useWorkers and width * height >= MacroblockBatch
    {
        try decodeTileBatches(ref inputs, ref target, ref colorState, ref alphaState, height)
    }
    else
    {
        for y in height
        {
            for x in width
            {
                var block: DecodedMacroblock
                try colorState.decode(ref inputs, ref stream.primary, ref block.low, ref block.high, x, y)
                if stream.alphaPlane
                {
                    var opacity: DecodedMacroblock
                    try alphaState.decode(ref inputs, ref stream.alpha, ref opacity.low, ref opacity.high, x, y)
                    try target.store(ref block, ref opacity, x, y)
                }
                else
                {
                    try target.store(ref block, ref block, x, y)
                }
            }
        }
    }

    if dcBits.truncated or lpBits.truncated or hpBits.truncated or flexBits.truncated
    {
        fail InvalidFormatError{"JPEG XR tile ends inside an entropy-coded element"}
    }
}

private struct TileRect
{
    left, top, width, height: u64
}

private struct ParallelTiles
{
    stream:       *const StreamHeader
    tiles:        [..] const TileRect
    color, alpha: *[4]ReconstructedPlane
    projection:   maybe *const SpatialProjection
}

private func decodeTileLane(work: *const ParallelTiles, lane, lanes: u64) fail
{
    var index = lane
    while index < work.tiles.count
    {
        let tile = work.tiles[index]
        try decodeLowTile(work.stream, index, tile.left, tile.top, tile.width, tile.height, work.color, work.alpha, work.projection)
        index += lanes
    }
}

private func decodeTiles(stream: *const StreamHeader, color, alpha: *[4]ReconstructedPlane, projection: maybe *const SpatialProjection = null) fail
{
    const MinimumParallelPixels = 262144_u64
    const MaximumWorkers        = 16_u64
    let count     = stream.tileWidths.count * stream.tileHeights.count
    let workers   = Math.min(Math.min(cast(u64, Swag.workerCount()) + 1, MaximumWorkers), count)
    let pixels    = cast(u64, stream.width) * stream.height
    let allocator = Swag.getContext().allocator
    let defaultAllocator: typeinfo = Swag.Allocator
    if pixels < MinimumParallelPixels or
       workers < 2 or
       not allocator or
       Swag.kindOf(allocator) != defaultAllocator
    {
        var y, index: u64
        for height in stream.tileHeights
        {
            var x: u64
            for width in stream.tileWidths
            {
                try decodeLowTile(stream, index, x, y, width, height, color, alpha, projection, useWorkers: true)
                x     += width
                index += 1
            }

            y += height
        }

        return
    }

    var tileBounds: Array!{TileRect}
    tileBounds.reserve(count)
    var y: u64
    for height in stream.tileHeights
    {
        var x: u64
        for width in stream.tileWidths
        {
            tileBounds.add({x, y, width, height})
            x += width
        }

        y += height
    }

    let batch = ParallelTiles{stream, tileBounds.toSlice(), color, alpha, projection}
    let work  = ref batch

    // Packet contexts and predictor rows belong to one tile. After all tiles have written
    // their disjoint rectangles, the frame reconstruction applies cross-tile overlap.
    var tasks: Swag.TaskGroup
    for lane in 1 until workers
    {
        tasks.spawn(func|work, lane, workers|() fail
        {
            try decodeTileLane(work, lane, workers)
        })
    }

    var error: Swag.Error
    catch
    {
        try decodeTileLane(work, 0, workers)
        try tasks.join()
    } into error
    {
        // Several lanes can fail. A single lane stops at the first failing tile of the file.
        tasks.wait()
        try decodeTileLane(work, 0, 1)
        try error.raise()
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
{
    try requireBoundedGrid(stream)
    let projection = SpatialProjection{output.buffer, channels, stream.depth == .Word, bottomUp}
    var color, alpha: [4]ReconstructedPlane
    try decodeTiles(stream, ref color, ref alpha, ref projection)
}

internal func reconstructFrame(stream: *const StreamHeader)->FrameSamples fail
{
    let channels = retainedChannels(ref stream.primary)
    if channels > 4
    {
        fail UnsupportedFormatError{"unsupported JPEG XR component count"}
    }

    try requireBoundedGrid(stream)
    var color, alpha: [4]ReconstructedPlane
    for component in channels
    {
        color[component].allocate(stream, ref stream.primary, component)
    }

    if stream.alphaPlane
    {
        alpha[0].allocate(stream, ref stream.alpha, 0)
    }

    try decodeTiles(stream, ref color, ref alpha)
    var frame: FrameSamples
    for component in channels
    {
        color[component].finish(stream)
        frame.color[component] = #move color[component].samples
    }

    if stream.alphaPlane
    {
        alpha[0].finish(stream)
        frame.alpha = #move alpha[0].samples
    }

    return #move frame
}

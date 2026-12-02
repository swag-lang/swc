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

    mtd decode(input: *BitInput, plane: const *PlaneHeader, coefficients: *[3] [16] s64, reset, adapt: bool) fail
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
                const ChromaOrder: [8]u8 = [0, 2, 1, 3, 4, 6, 5, 7]
                const Remap:       [7]u8 = [4, 2, 1, 3, 6, 5, 7]
                let size  = plane.model == .Yuv420 ? 4_u32 : 8_u32
                let start = 16 - ((size - 1) * 2)
                if (pattern >> component) & 1
                {
                    var combined: [16]s64
                    count[1] = try .levels.decode!{false}(input, 1, start, null, &combined)
                    for sample in size - 1
                    {
                        let idx = Remap[sample + (size == 4 ? 1 : 0)]
                        coefficients[][1][idx] = combined[start + sample * 2]
                        coefficients[][2][idx] = combined[start + sample * 2 + 1]
                    }
                }

                let bits = .model.bits[1]
                if bits
                {
                    for sample in 1 until size
                    {
                        let index = ChromaOrder[sample]
                        let u     = &coefficients[][1]
                        let v     = &coefficients[][2]
                        u[][index] = refineLow(input, u[][index], bits)
                        v[][index] = refineLow(input, v[][index], bits)
                    }
                }

                continue
            }

            let output = &coefficients[][component]
            if (pattern >> component) & 1
            {
                let decoded = try .levels.decode!{true}(input, group, 1, &.scan, output)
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
                            output[][index] = refineLow(input, output[][index], bits)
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
    coefficients: [3] [16] s64
    quant:        u8
}

private func predictLow(block: *LowMacroblock, left, above: const *LowMacroblock, mode: DcPrediction, plane: const *PlaneHeader)
{
    let fromLeft  = mode == .Left and block.quant == left.quant
    let fromAbove = mode == .Above and block.quant == above.quant
    for component in plane.channels
    {
        let destination = &block.coefficients[component]
        if component and subsampled(plane.model)
        {
            if fromLeft
            {
                let source = &left.coefficients[component]
                destination[][2] += source[][2]
                if plane.model == .Yuv422
                {
                    destination[][4] += source[][4]
                    destination[][6] += source[][6]
                }
            }
            else if plane.model == .Yuv422
            {
                if fromAbove
                {
                    let source = &above.coefficients[component]
                    destination[][4] += source[][4]
                    destination[][1] += source[][5]
                }

                if mode == .Above
                {
                    destination[][5] += destination[][1]
                }
            }
            else if fromAbove
            {
                let source = &above.coefficients[component]
                destination[][1] += source[][1]
            }
        }
        else if fromLeft or fromAbove
        {
            let source = fromLeft ? &left.coefficients[component] : &above.coefficients[component]
            let step   = fromLeft ? 4 : 1
            for offset in 1 until 4
            {
                let index = step * offset
                destination[][index] += source[][index]
            }
        }
    }
}

private struct PlaneCoefficients
{
    low:  Array!{LowMacroblock}
    high: Array!{HighMacroblock}
}

private impl PlaneCoefficients
{
    mtd allocate(count: u64, bands: u8)
    {
        .low.resize(count)
        if bands > 2
        {
            .high.resize(count)
        }
    }
}

private struct TileInputs
{
    dc, low, high: *BitInput
    flex: *BitInput? = null
    trim: u32
}

private struct TileCoding
{
    dc:    DcContext
    low:   LowContext
    high:  HighContext
    quant: Quantization
    steps: [3][16][3]s64
    edge:  LowMacroblock
}

private impl TileCoding
{
    mtd start(inputs: const *TileInputs, plane: const *PlaneHeader) fail
    {
        .dc.reset()
        .low.reset()
        .high.reset()
        try readTileQuantizers(inputs.dc, plane, 0, &.quant)
        if plane.bands > 1
        {
            try readTileQuantizers(inputs.low, plane, 1, &.quant)
        }

        if plane.bands > 2
        {
            try readTileQuantizers(inputs.high, plane, 2, &.quant)
        }

        for band in 3
        {
            // An omitted LP band consists entirely of zero coefficients.
            for index in Math.max(1_u8, .quant.counts[band])
            {
                for component in plane.channels
                {
                    let shift = band == 2 or not component ? 1_u32 : 0_u32
                    .steps[band][index][component] = dequantizationStep(.quant.values[band][index][component], plane.scaled, shift)
                }
            }
        }
    }

    mtd decode(inputs: const *TileInputs, plane: const *PlaneHeader, coefficients: *PlaneCoefficients, at, stride, x, y, tileWidth: u64) fail
    {
        let withLow  = plane.bands > 1
        let withHigh = plane.bands > 2
        let blocks   = coefficients.low.toSlice()
        let block    = &blocks[at]
        let prior    = x ? &blocks[at - 1] : &.edge
        let above    = y ? &blocks[at - stride] : &.edge
        let diagonal = x and y ? &blocks[at - stride - 1] : &.edge
        let reset    = (x & 15) == 0
        let adapt    = reset or x + 1 == tileWidth
        if withLow
        {
            block.quant = try readQpIndex(inputs.low, .quant.counts[1])
        }

        var highQp: u8
        if withHigh
        {
            highQp = .quant.inherits[2] ? block.quant : (try readQpIndex(inputs.high, .quant.counts[2]))
        }

        .dc.decode(inputs.dc, plane, &block.dc, adapt)
        let choice = dcPredictor(&prior.dc, &above.dc, &diagonal.dc, plane.model, x, y)
        applyDcPrediction(&block.dc, &prior.dc, &above.dc, choice, plane)
        if withLow
        {
            try .low.decode(inputs.low, plane, &block.coefficients, reset, adapt)
            predictLow(block, prior, above, choice, plane)
        }

        if withHigh
        {
            let highs     = coefficients.high.toSlice()
            let hp        = &highs[at]
            let hpLeft    = x ? &highs[at - 1] : null
            let hpAbove   = y ? &highs[at - stride] : null
            let direction = highPredictor(&block.coefficients, plane)
            let flex      = plane.bands == 4 ? inputs.flex : null
            .high.decodePattern(inputs.high, &hp.pattern, hpLeft, hpAbove, plane)
            try .high.decode(inputs.high, flex, plane, hp, direction, .steps[2][highQp], inputs.trim, reset, adapt)
        }
    }

    mtd dequantize(plane: const *PlaneHeader, block: *LowMacroblock) fail
    {
        for component in plane.channels
        {
            let quantDc = .steps[0][0][component]
            let quantLp = .steps[1][block.quant][component]
            let values  = &block.coefficients[component]
            values[][0] = try quantizeCoefficient(block.dc[component], quantDc)
            let count = blockColumns(plane.model, component) * blockRows(plane.model, component)
            for coefficient in 1 until count
            {
                values[][coefficient] = try quantizeCoefficient(values[][coefficient], quantLp)
            }
        }
    }
}

private func decodeLowTile(stream: const *StreamHeader, index, left, top, width, height: u64, color, alpha: *PlaneCoefficients) fail
{
    let packet   = index * (stream.frequency ? stream.primary.bands : 1)
    let withFlex = stream.primary.bands == 4 and (not stream.frequency or stream.offsets[packet + 3] != MissingPacket)
    var dcBits, lpBits, hpBits, flexBits: BitInput = {data: []}
    try startTile(stream, packet, &dcBits)
    var trim: u32
    if stream.frequency
    {
        if stream.primary.bands > 1
        {
            try startTile(stream, packet + 1, &lpBits)
        }

        if stream.primary.bands > 2
        {
            try startTile(stream, packet + 2, &hpBits)
        }

        if withFlex
        {
            try startTile(stream, packet + 3, &flexBits)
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
        dc: &dcBits,
        low: stream.frequency ? &lpBits : &dcBits,
        high: stream.frequency ? &hpBits : &dcBits,
        flex: withFlex ? (stream.frequency ? &flexBits : &dcBits) : null,
        trim: trim}
    var colorState, alphaState: TileCoding
    try colorState.start(&inputs, &stream.primary)
    if stream.alphaPlane
    {
        try alphaState.start(&inputs, &stream.alpha)
    }

    for y in height
    {
        for x in width
        {
            let at = (top + y) * stream.columns + left + x
            try colorState.decode(&inputs, &stream.primary, color, at, stream.columns, x, y, width)
            if stream.alphaPlane
            {
                try alphaState.decode(&inputs, &stream.alpha, alpha, at, stream.columns, x, y, width)
            }
        }
    }

    if dcBits.truncated or lpBits.truncated or hpBits.truncated or flexBits.truncated
    {
        fail InvalidFormatError{"JPEG XR tile ends inside an entropy-coded element"}
    }

    for y in height
    {
        for x in width
        {
            let at = (top + y) * stream.columns + left + x
            try colorState.dequantize(&stream.primary, &color.low[at])
            if stream.alphaPlane
            {
                try alphaState.dequantize(&stream.alpha, &alpha.low[at])
            }
        }
    }
}

private func decodeCoefficients(stream: const *StreamHeader, color, alpha: *PlaneCoefficients) fail
{
    if stream.primary.channels > 3
    {
        fail UnsupportedFormatError{"unsupported JPEG XR component count"}
    }

    let count = cast(u64, stream.columns) * stream.rows
    if count > 524288
    {
        fail UnsupportedFormatError{"JPEG XR transform grid exceeds the pixel limit"}
    }

    color.allocate(count, stream.primary.bands)
    if stream.alphaPlane
    {
        alpha.allocate(count, stream.alpha.bands)
    }

    var y, index: u64
    for height in stream.tileHeights
    {
        var x: u64
        for width in stream.tileWidths
        {
            try decodeLowTile(stream, index, x, y, width, height, color, alpha)
            x     += width
            index += 1
        }

        y += height
    }
}

private func reconstructPlane(stream: const *StreamHeader, plane: const *PlaneHeader, coefficients: const *PlaneCoefficients)->[3]Array!{s64}
{
    let macroblocks = coefficients.low.toSlice()
    let highs       = coefficients.high.toSlice()
    var output: [3]Array!{s64}
    for component in plane.channels
    {
        let columns  = blockColumns(plane.model, component)
        let rows     = blockRows(plane.model, component)
        let mbWidth  = cast(u64, columns) * 4
        let mbHeight = cast(u64, rows) * 4
        let width    = cast(u64, stream.columns) * mbWidth
        let height   = cast(u64, stream.rows) * mbHeight
        output[component].resize(width * height)
        let pixels   = output[component].toSlice()
        let scale    = component and plane.scaled ? 2_s64 : 1_s64
        let lowWidth = width / 4
        var lowGrid: Array!{s64}
        if stream.overlap == 2
        {
            lowGrid.resize(width * height / 16)
            for &macroblock, index in macroblocks
            {
                let left  = index % stream.columns * columns
                let top   = index / stream.columns * rows
                let block = inverseLow(&macroblock.coefficients[component], columns, rows)
                for yy in rows
                {
                    for xx in columns
                    {
                        lowGrid[(top + yy) * lowWidth + left + xx] = block[yy * columns + xx] * scale
                    }
                }
            }

            if columns == 2
            {
                filterPlane!{true}(lowGrid.toSlice(), stream, columns, rows)
            }
            else
            {
                filterPlane!{false}(lowGrid.toSlice(), stream, columns, rows)
            }
        }

        for &macroblock, index in macroblocks
        {
            let left = index % stream.columns * mbWidth
            let top  = index / stream.columns * mbHeight
            var lows: [16]s64
            if lowGrid.count
            {
                for yy in rows
                {
                    for xx in columns
                    {
                        lows[yy * columns + xx] = lowGrid[(top / 4 + yy) * lowWidth + left / 4 + xx]
                    }
                }
            }
            else
            {
                let block = inverseLow(&macroblock.coefficients[component], columns, rows)
                for sample in columns * rows
                {
                    lows[sample] = block[sample] * scale
                }
            }

            for blockIndex in columns * rows
            {
                var block: [16]s64
                if highs.count
                {
                    let values = &highs[index].coefficients[component][blockIndex]
                    for coefficient in 1 until 16
                    {
                        block[coefficient] = values[][coefficient]
                    }
                }

                block[0] = lows[blockIndex]
                let samples = inverse4x4(&block)
                let x       = left + (blockIndex % columns) * 4
                let y       = top + (blockIndex / columns) * 4
                for yy in 4
                {
                    for xx in 4
                    {
                        pixels[(y + yy) * width + x + xx] = samples[yy * 4 + xx]
                    }
                }
            }
        }

        if stream.overlap
        {
            filterPlane!{false}(pixels, stream, mbWidth, mbHeight)
        }
    }

    return #move output
}

internal struct FrameSamples
{
    color: [3]Array!{s64}
    alpha: Array!{s64}
}

internal func reconstructFrame(stream: const *StreamHeader)->FrameSamples fail
{
    var color, alpha: PlaneCoefficients
    try decodeCoefficients(stream, &color, &alpha)
    var frame: FrameSamples
    frame.color = reconstructPlane(stream, &stream.primary, &color)
    if stream.alphaPlane
    {
        var opacity = reconstructPlane(stream, &stream.alpha, &alpha)
        frame.alpha = #move opacity[0]
    }

    return #move frame
}

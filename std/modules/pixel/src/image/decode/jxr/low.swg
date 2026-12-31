//! JPEG XR lowpass coding, macroblock prediction and tile quantization.
#global #[Swag.StrictSafety]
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
                        (deref coefficients)[1][index] = refineLow(input, (deref coefficients)[1][index], bits)
                        (deref coefficients)[2][index] = refineLow(input, (deref coefficients)[2][index], bits)
                    }
                }

                continue
            }

            var values: [16]s64
            if (pattern >> component) & 1
            {
                let decoded = try .levels.decode!{true}(input, group, 1, ref .scan, ref values)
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
                            values[index] = refineLow(input, values[index], bits)
                        }
                    }
                }
            }

            if component < retainedChannels(plane)
            {
                (deref coefficients)[component] = values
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
        let destination = block.coefficients[component][0 to]
        if component and subsampled(plane.model)
        {
            if fromLeft
            {
                let source = left.coefficients[component][0 to]
                destination[2] += source[2]
                if plane.model == .Yuv422
                {
                    destination[4] += source[4]
                    destination[6] += source[6]
                }
            }
            else if plane.model == .Yuv422
            {
                if fromAbove
                {
                    let source = above.coefficients[component][0 to]
                    destination[4] += source[4]
                    destination[1] += source[5]
                }

                if mode == .Above
                {
                    destination[5] += destination[1]
                }
            }
            else if fromAbove
            {
                let source = above.coefficients[component][0 to]
                destination[1] += source[1]
            }
        }
        else if fromLeft or fromAbove
        {
            let source = fromLeft ? left.coefficients[component][0 to] : above.coefficients[component][0 to]
            let step   = fromLeft ? 4 : 1
            for offset in 1 until 4
            {
                let index = step * offset
                destination[index] += source[index]
            }
        }
    }
}

internal struct TileInputs
{
    #[Swag.View]
    dc, low, high: *BitInput
    #[Swag.View]
    flex: maybe *BitInput = null
    trim: u32
}

// The dequantization steps of a tile: those of a band, then of a quantizer, then of a component.
internal struct TileSteps
{
    values: [3][16][4]s64
}

internal struct TileCoding
{
    dc:       DcContext
    low:      LowContext
    high:     HighContext
    quant:    Quantization
    edge:     LowMacroblock
    diagonal: LowMacroblock
    previous: Array!{LowMacroblock}
    masks:    Array!{#type [16]u32}
}

internal impl TileCoding
{
    mtd start(inputs: *const TileInputs, plane: *const PlaneHeader, width: u64, steps: *TileSteps) fail
        where ends .masks
        where ends .previous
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
                    steps.values[band][index][component] = dequantizationStep(.quant.values[band][index][component], plane.scaled, shift)
                }
            }
        }
    }

    mtd decode(inputs: *const TileInputs, plane: *const PlaneHeader, steps: *const TileSteps, block: *LowMacroblock, hp: *HighMacroblock, x, y: u64) fail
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
            let hpLeft:  maybe *const ([16]u32) = x ? ref .masks[x - 1] : null
            let hpAbove: maybe *const ([16]u32) = y ? ref .masks[x] : null
            let direction                       = highPredictor(ref block.coefficients, plane)
            let flex                            = plane.bands == 4 ? inputs.flex : null
            .high.decodePattern(inputs.high, ref hp.pattern, hpLeft, hpAbove, plane)
            .masks[x] = hp.pattern
            try .high.decode(inputs.high, flex, plane, hp, direction, steps.values[2][highQp], inputs.trim, reset, adapt)
        }

        if y
        {
            .diagonal = deref above
        }

        .previous[x] = deref block
    }
}

internal impl TileSteps
{
    #[Swag.Inline]
    mtd const lowSamples(plane: *const PlaneHeader, block: *const LowMacroblock, component: u64, columns, rows: u32)->[16]s64 fail
    {
        let quantDc = .values[0][0][component]
        let quantLp = .values[1][block.quant][component]
        let values  = block.coefficients[component][0 to]
        var coefficients: [16]s64
        coefficients[0] = try quantizeCoefficient(block.dc[component], quantDc)
        let count = columns * rows
        for coefficient in 1 until count
        {
            coefficients[coefficient] = try quantizeCoefficient(values[coefficient], quantLp)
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
}

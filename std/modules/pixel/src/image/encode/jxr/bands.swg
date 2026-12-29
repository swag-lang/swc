#global #[Swag.StrictSafety]

//! Encode JPEG XR lowpass and highpass bands using the decoder's adaptive models.
#global namespace Jxr

using Swag, Core

#[Swag.Inline]
private func coarse(value: s64, bits: u32)->s64
{
    let magnitude = Math.abs(value) >> bits
    return value < 0 ? -magnitude : magnitude
}

#[Swag.Inline]
private func writeFraction(output: *BitOutput, value: s64, bits: u32, trim = 0_u32)
{
    let magnitude = cast(u32, Math.abs(value)) >> trim
    let fraction  = magnitude & ((1_u32 << bits) - 1)
    let sign      = cast(u32, fraction != 0 and magnitude == fraction)
    output.put((fraction << sign) | (cast(u32, value < 0) & sign), bits + sign)
}

internal impl LowContext
{
    mtd encode!{Model: ColorModel}(output: *BitOutput, plane: *const PlaneHeader, coefficients: *const ([4][16]s64), reset, adapt: bool)
        where ends output.bytes
    {
        if reset
        {
            .scan.resetTotals()
        }

        const Narrow  = Model == ColorModel.Yuv420 or Model == ColorModel.Yuv422
        const Encoded = Narrow ? 2_u32 : Model == ColorModel.Gray ? 1_u32 : 3_u32
        const Maximum = (1_u32 << Encoded) - 1
        const Samples = Model == ColorModel.Yuv420 ? 4_u32 : 8_u32
        const Start   = 16 - ((Samples - 1) * 2)
        var integer: [3][16]s64
        var mask:    u32
        for component in Encoded
        {
            let group = component ? 1 : 0
            let bits  = .model.bits[group]
            #static if Narrow
            {
                if component
                {
                    for sample in Samples - 1
                    {
                        let index  = ChromaRemap[sample + (Samples == 4 ? 1 : 0)]
                        let first  = coarse((deref coefficients)[1][index], bits)
                        let second = coarse((deref coefficients)[2][index], bits)
                        integer[1][Start + sample * 2]     = first
                        integer[1][Start + sample * 2 + 1] = second
                        if first or second
                        {
                            mask |= 2
                        }
                    }

                    continue
                }
            }

            for coefficient in 1 until 16
            {
                let value = coarse((deref coefficients)[component][coefficient], bits)
                integer[component][coefficient] = value
                if value
                {
                    mask |= 1_u32 << component
                }
            }
        }

        #static if Encoded > 1
        {
            if .zeroCount <= 0 or .fullCount < 0
            {
                let pattern = .fullCount < .zeroCount ? Maximum - mask : mask
                if not pattern
                {
                    output.put(0, 1)
                }
                else
                {
                    #static if Narrow
                    {
                        output.put(pattern == 1 ? 2_u32 : pattern + 4, pattern == 1 ? 2_u32 : 3_u32)
                    }
                    else
                    {
                        output.put(pattern == 1 ? 4_u32 : 8 | pattern, pattern == 1 ? 3_u32 : 4_u32)
                    }
                }
            }
            else
            {
                output.put(mask, Encoded)
            }

            .zeroCount = Math.clamp(.zeroCount + (mask == 0 ? -3 : 1), -8, 7)
            .fullCount = Math.clamp(.fullCount + (mask == Maximum ? -3 : 1), -8, 7)
        }
        else
        {
            output.put(mask, 1)
        }

        var count: [2]u32
        for component in Encoded
        {
            let group = component ? 1 : 0
            let bits  = .model.bits[group]
            #static if Narrow
            {
                if component
                {
                    if mask & 2
                    {
                        count[1] = .levels.encode!{false}(output, 1, null, ref integer[1], Start)
                    }

                    if bits
                    {
                        for sample in 1 until Samples
                        {
                            let index = ChromaOrder[sample]
                            writeFraction(output, (deref coefficients)[1][index], bits)
                            writeFraction(output, (deref coefficients)[2][index], bits)
                        }
                    }

                    continue
                }
            }

            if mask & (1_u32 << component)
            {
                count[group] += .levels.encode!{true}(output, group, ref .scan, ref integer[component])
            }

            if bits
            {
                for coefficient in 1 until 16
                {
                    writeFraction(output, (deref coefficients)[component][Transpose[coefficient]], bits)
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

private func invertBlockPrediction(model: *PatternModel, actual, seed, blocks: u32)->u32
{
    var pattern = actual
    if model.state == 0
    {
        if blocks == 16
        {
            pattern ^= (pattern & 0x3300) << 2
            pattern ^= (pattern & 0xCC) << 6
            pattern ^= (pattern & 0x33) << 2
            pattern ^= 0x20 & (pattern << 1)
            pattern ^= 0x10 & (pattern << 3)
        }
        else
        {
            if blocks == 8
            {
                pattern ^= (pattern & 0x30) << 2
                pattern ^= (pattern & 0x0C) << 2
            }

            pattern ^= (pattern & 0x03) << 2
        }

        pattern ^= 0x02 & (pattern << 1)
        pattern ^= seed
    }
    else if model.state == 2
    {
        pattern ^= (1_u32 << blocks) - 1
    }

    model.observe(actual, blocks)
    return pattern
}

private func writePattern(output: *BitOutput, mask, count: u32)
{
    switch count
    {
    case 1:
        output.put(Swag.trailingZeros(mask), 2)

    case 2:
        for pattern, index in TwoBitPatterns where pattern == mask
        {
            output.put(cast(u32, index < 2 ? index : index + 2), index < 2 ? 2 : 3)
            break
        }

    case 3:
        output.put(Swag.trailingZeros(15 ^ mask), 2)
    }
}

private func buildBlockPatternCodes()->[16]u32
{
    var map: [16]u32
    for first, group in PatternStart
    {
        for extra in 1_u32 << PatternExtraBits[group]
        {
            map[BlockPatterns[first + extra]] = (cast(u32, group) << 4) | cast(u32, extra)
        }
    }

    return map
}

private const BlockPatternCodes = #run buildBlockPatternCodes()

#[Swag.Inline]
private func chromaGroup!{Model: ColorModel}(mask, group: u32)->u32
{
    #static if Model == ColorModel.Yuv420
    {
        return (mask >> group) & 1
    }
    else if Model == ColorModel.Yuv422
    {
        return (mask >> Chroma422Shifts[group]) & 5
    }
    else
    {
        return (mask >> (group * 4)) & 15
    }
}

private func writeBlockPatterns!{Model: ColorModel}(state: *HighContext, output: *BitOutput, masks: [3]u32)
{
    const Narrow = Model == ColorModel.Yuv420 or Model == ColorModel.Yuv422
    let unionMask = masks[1] | masks[2]
    var selected: u32
    for index in 4
    {
        #static if Narrow
        {
            let occupied = ((masks[0] >> (index * 4)) & 15) | chromaGroup!{Model}(unionMask, cast(u32, index))
        }
        else
        {
            let occupied = ((masks[0] | unionMask) >> (index * 4)) & 15
        }

        if occupied
        {
            selected |= 1_u32 << index
        }
    }

    let count = Swag.countOnes(selected)
    output.code(GroupCodes[state.groupCount.table][count])
    state.groupCount.score += GroupDelta[count]
    writePattern(output, selected, count)
    for index in 4
    {
        if not (selected & (1_u32 << index))
        {
            continue
        }

        let shift = index * 4
        let luma  = (masks[0] >> shift) & 15
        let code  = BlockPatternCodes[luma]
        let group = code >> 4
        #static if Model == ColorModel.Gray
        {
            let symbol = group - 1
            output.code(GroupCodes[state.blockCount.table][symbol])
            state.blockCount.score += GroupDelta[symbol]
            output.put(code & 15, PatternExtraBits[group])
        }
        else
        {
            let first  = chromaGroup!{Model}(masks[1], cast(u32, index))
            let second = chromaGroup!{Model}(masks[2], cast(u32, index))
            let chroma = (first ? 1_u32 : 0_u32) | (second ? 2_u32 : 0_u32)
            let symbol = chroma ? Math.min(8_u32, group + 5) : group - 1
            output.code(ColorCodes[state.blockCount.table][symbol])
            state.blockCount.score += ColorDelta[symbol]
            if chroma
            {
                output.code(ThreeCodes[chroma - 1])
                if group >= 3
                {
                    output.code(ThreeCodes[group - 3])
                }
            }

            output.put(code & 15, PatternExtraBits[group])
            #static if Model != ColorModel.Yuv420
            {
                for mask in [first, second] where mask
                {
                    #static if Model == ColorModel.Yuv422
                    {
                        output.code(ThreeCodes[mask == 1 ? 0 : mask == 4 ? 1 : 2])
                    }
                    else
                    {
                        let ones = Swag.countOnes(mask)
                        output.code(ChromaCodes[ones - 1])
                        writePattern(output, mask, ones)
                    }
                }
            }
        }
    }
}

// The packets of a tile: one for all the bands, or one for each.
internal struct TileOutputs
{
    bits: [4] BitOutput
    low, high, flex: u64     // Places in `bits` of the bands that follow the DC one
}

internal impl HighContext
{
    mtd encode!{Model: ColorModel}(outputs: *TileOutputs, plane: *const PlaneHeader, highs: *const ([3][16][16]s64), current: *[16]u32, left, above: maybe *const ([16]u32), prediction: HighPrediction, trim: u32, reset, adapt: bool)
        where ends outputs
    {
        if reset
        {
            .scans[0].resetTotals()
            .scans[1].resetTotals()
        }

        let scan = ref .scans[prediction == .Above ? 1 : 0]
        var integer: [3][16][16]s64
        var masks:   [3]u32
        for component in plane.channels
        {
            let group  = component ? 1 : 0
            let bits   = .model.bits[group]
            let width  = blockColumns(Model, component)
            let blocks = width * blockRows(Model, component)
            var actual: u32
            for encodedIndex in blocks
            {
                let blockIndex = width == 4 ? BlockOrder[encodedIndex] : encodedIndex
                var gain: s64
                if bits
                {
                    for coefficient in 1 until 16
                    {
                        let value = coarse((deref highs)[component][blockIndex][coefficient], bits)
                        integer[component][blockIndex][coefficient] = value
                        gain |= value
                    }
                }
                else
                {
                    for coefficient in 1 until 16
                    {
                        gain |= (deref highs)[component][blockIndex][coefficient]
                    }
                }

                if gain
                {
                    actual |= 1_u32 << encodedIndex
                }
            }

            let upperBit = blocks == 16 ? 10 : blocks == 8 ? 6 : 2
            let leftBit  = blocks == 16 ? 5 : 1
            let seed     = left ? ((deref left)[component] >> leftBit) & 1 : above ? ((deref above)[component] >> upperBit) & 1 : 1_u32
            masks[component] = invertBlockPrediction(ref .patterns[group], actual, seed, blocks)
            (deref current)[component] = actual
        }

        writeBlockPatterns!{Model}(me, ref outputs.bits[outputs.high], masks)
        var count: [2]u32
        for component in plane.channels
        {
            let group  = component ? 1 : 0
            let bits   = .model.bits[group]
            let mask   = (deref current)[component]
            let refine = bits > trim ? bits - trim : 0_u32
            let width  = blockColumns(Model, component)
            let blocks = width * blockRows(Model, component)
            for encodedIndex in blocks
            {
                let blockIndex = width == 4 ? BlockOrder[encodedIndex] : encodedIndex
                if mask & (1_u32 << encodedIndex)
                {
                    if bits
                    {
                        count[group] += .levels.encode!{true}(ref outputs.bits[outputs.high], group, scan, ref integer[component][blockIndex])
                    }
                    else
                    {
                        count[group] += .levels.encode!{true}(ref outputs.bits[outputs.high], group, scan, ref (deref highs)[component][blockIndex])
                    }
                }

                if refine
                {
                    for coefficient in 1 until 16
                    {
                        writeFraction(ref outputs.bits[outputs.flex], (deref highs)[component][blockIndex][Transpose[coefficient]], refine, trim)
                    }
                }
            }
        }

        .model.update(2, plane, count)
        if adapt
        {
            .levels.adapt()
            .groupCount.adapt()
            .blockCount.adapt()
        }
    }
}

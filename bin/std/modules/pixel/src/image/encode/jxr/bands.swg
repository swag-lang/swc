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
private func writeFraction(output: *BitOutput, value: s64, bits: u32)
{
    let magnitude = cast(u32, Math.abs(value))
    let fraction  = magnitude & ((1_u32 << bits) - 1)
    let sign      = cast(u32, fraction != 0 and magnitude == fraction)
    output.put((fraction << sign) | (cast(u32, value < 0) & sign), bits + sign)
}

internal impl LowContext
{
    mtd encode(output: *BitOutput, plane: const *PlaneHeader, coefficients: const *[4][16]s64, reset, adapt: bool)
    {
        if reset
        {
            .scan.resetTotals()
        }

        var integer: [3][16]s64
        var mask:    u32
        for component in plane.channels
        {
            let group = component ? 1 : 0
            let bits  = .model.bits[group]
            for coefficient in 1 until 16
            {
                let value = coarse(coefficients[][component][coefficient], bits)
                integer[component][coefficient] = value
                if value
                {
                    mask |= 1_u32 << component
                }
            }
        }

        if plane.channels == 3
        {
            if .zeroCount <= 0 or .fullCount < 0
            {
                let pattern = .fullCount < .zeroCount ? 7 - mask : mask
                if not pattern
                {
                    output.put(0, 1)
                }
                else if pattern == 1
                {
                    output.put(4, 3)
                }
                else
                {
                    output.put(8 | pattern, 4)
                }
            }
            else
            {
                output.put(mask, 3)
            }

            .zeroCount = Math.clamp(.zeroCount + (mask == 0 ? -3 : 1), -8, 7)
            .fullCount = Math.clamp(.fullCount + (mask == 7 ? -3 : 1), -8, 7)
        }
        else
        {
            output.put(mask, 1)
        }

        var count: [2]u32
        for component in plane.channels
        {
            let group = component ? 1 : 0
            if mask & (1_u32 << component)
            {
                count[group] += .levels.encode(output, group, &.scan, &integer[component])
            }

            let bits = .model.bits[group]
            if bits
            {
                for coefficient in 1 until 16
                {
                    writeFraction(output, coefficients[][component][Transpose[coefficient]], bits)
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

private func invertBlockPrediction(model: *PatternModel, actual, seed: u32)->u32
{
    var pattern = actual
    if model.state == 0
    {
        pattern ^= (pattern & 0x3300) << 2
        pattern ^= (pattern & 0xCC) << 6
        pattern ^= (pattern & 0x33) << 2
        pattern ^= 0x20 & (pattern << 1)
        pattern ^= 0x10 & (pattern << 3)
        pattern ^= 0x02 & (pattern << 1)
        pattern ^= seed
    }
    else if model.state == 2
    {
        pattern ^= 0xFFFF
    }

    model.observe(actual, 16)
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

private func writeBlockPatterns(state: *HighContext, output: *BitOutput, masks: [3]u32, colors: u8)
{
    let unionMask = masks[0] | masks[1] | masks[2]
    var selected: u32
    for index in 4
    {
        if (unionMask >> (index * 4)) & 15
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
        if colors == 1
        {
            let symbol = group - 1
            output.code(GroupCodes[state.blockCount.table][symbol])
            state.blockCount.score += GroupDelta[symbol]
            output.put(code & 15, PatternExtraBits[group])
            continue
        }

        let first  = (masks[1] >> shift) & 15
        let second = (masks[2] >> shift) & 15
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
        for mask in [first, second]
        {
            if mask
            {
                let ones = Swag.countOnes(mask)
                output.code(ChromaCodes[ones - 1])
                writePattern(output, mask, ones)
            }
        }
    }
}

internal impl HighContext
{
    mtd encode(output: *BitOutput, plane: const *PlaneHeader, highs: const *[3][16][16]s64, current: *[16]u32, left, above: const *[16]u32?, prediction: HighPrediction, reset, adapt: bool)
    {
        if reset
        {
            .scans[0].resetTotals()
            .scans[1].resetTotals()
        }

        let scan = &.scans[prediction == .Above ? 1 : 0]
        var integer: [3][16][16]s64
        var masks:   [3]u32
        for component in plane.channels
        {
            let group = component ? 1 : 0
            let bits  = .model.bits[group]
            var actual: u32
            for encodedIndex in 16
            {
                let blockIndex = BlockOrder[encodedIndex]
                var gain: s64
                let values     = &highs[][component][blockIndex]
                if bits
                {
                    for coefficient in 1 until 16
                    {
                        let value = coarse(values[][coefficient], bits)
                        integer[component][blockIndex][coefficient] = value
                        gain |= value
                    }
                }
                else
                {
                    for coefficient in 1 until 16
                    {
                        gain |= values[][coefficient]
                    }
                }

                if gain
                {
                    actual |= 1_u32 << encodedIndex
                }
            }

            let seed = left ? (left[][component] >> 5) & 1 : above ? (above[][component] >> 10) & 1 : 1_u32
            masks[component]     = invertBlockPrediction(&.patterns[group], actual, seed)
            current[][component] = actual
        }

        writeBlockPatterns(me, output, masks, plane.channels)
        var count: [2]u32
        for component in plane.channels
        {
            let group = component ? 1 : 0
            let bits  = .model.bits[group]
            let mask  = current[][component]
            for encodedIndex in 16
            {
                let blockIndex = BlockOrder[encodedIndex]
                if mask & (1_u32 << encodedIndex)
                {
                    let coefficients = bits ? &integer[component][blockIndex] : &highs[][component][blockIndex]
                    count[group] += .levels.encode(output, group, scan, coefficients)
                }

                if bits
                {
                    for coefficient in 1 until 16
                    {
                        writeFraction(output, highs[][component][blockIndex][Transpose[coefficient]], bits)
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

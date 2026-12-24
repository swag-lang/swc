//! Highpass block patterns, entropy coding, and prediction. ITU-T T.832 §§8.7.17–19 and 9.6.3.
#global namespace Jxr

using Swag, Core, Core.Errors

internal const GroupCodes: [2][5]VlcCode = [
    [{bits: 1, size: 1}, {bits: 1, size: 2}, {bits: 1, size: 3}, {bits: 0, size: 4}, {bits: 1, size: 4}],
    [{bits: 1, size: 1}, {bits: 0, size: 3}, {bits: 1, size: 3}, {bits: 2, size: 3}, {bits: 3, size: 3}]]
internal const ColorCodes: [2][9]VlcCode = [
    [{bits: 2, size: 3}, {bits: 0, size: 5}, {bits: 2, size: 4}, {bits: 1, size: 5}, {bits: 2, size: 5}, {bits: 1, size: 1}, {bits: 3, size: 3}, {bits: 3, size: 5}, {bits: 3, size: 4}],
    [{bits: 1, size: 1}, {bits: 1, size: 3}, {bits: 2, size: 3}, {bits: 1, size: 4}, {bits: 1, size: 6}, {bits: 3, size: 3}, {bits: 1, size: 5}, {bits: 0, size: 7}, {bits: 1, size: 7}]]
internal const ThreeCodes:  [3]VlcCode = [{bits: 1, size: 1}, {bits: 1, size: 2}, {bits: 0, size: 2}]
internal const ChromaCodes: [4]VlcCode = [{bits: 1, size: 1}, {bits: 1, size: 2}, {bits: 0, size: 3}, {bits: 1, size: 3}]
internal const GroupDelta:  [5]s32     = [0, -1, 0, 1, 1]
internal const ColorDelta:  [9]s32     = [2, 2, 1, 1, -1, -2, -2, -2, -3]
internal const BlockOrder:  [16]u8     = [0, 1, 4, 5, 2, 3, 6, 7, 8, 9, 12, 13, 10, 11, 14, 15]
internal const Transpose:   [16]u8     = [0, 4, 8, 12, 1, 5, 9, 13, 2, 6, 10, 14, 3, 7, 11, 15]

internal const PatternExtraBits: [6]u32  = [0, 2, 1, 2, 2, 0]
internal const PatternStart:     [6]u32  = [0, 4, 2, 8, 12, 1]
internal const BlockPatterns:    [16]u32 = [0, 15, 3, 12, 1, 2, 4, 8, 5, 6, 9, 10, 7, 11, 13, 14]
internal const TwoBitPatterns:   [6]u32  = [3, 5, 6, 9, 10, 12]

internal const Chroma422Shifts: [4]u32 = [0, 1, 4, 5]

private const GroupLookup  = #run compileVlcSet!{4, 2, 5}(GroupCodes)
private const ColorLookup  = #run compileVlcSet!{7, 2, 9}(ColorCodes)
private const ThreeLookup  = #run compileVlc!{2}(ThreeCodes)
private const ChromaLookup = #run compileVlc!{3}(ChromaCodes)

private func refinePattern(input: *BitInput, count: u32)->u32
{
    switch count
    {
    case 0:
        return 0

    case 1:
        return 1_u32 << (input.entropy(2))

    case 2:
        let prefix = input.entropy(2)
        return TwoBitPatterns[prefix < 2 ? prefix : (prefix << 1) - 2 + (input.entropy(1))]

    case 3:
        return 15 ^ (1_u32 << (input.entropy(2)))

    default:
        return 15
    }
}

internal struct PatternModel
{
    ones:  s32 = -4
    zeros: s32 = 4
    state: u32
}

internal impl PatternModel
{
    mtd predict(residual, seed, blocks: u32)->u32
    {
        var mask = residual
        if .state == 0
        {
            mask ^= seed
            mask ^= 0x02 & (mask << 1)
            if blocks == 16
            {
                mask ^= 0x10 & (mask << 3)
                mask ^= 0x20 & (mask << 1)
                mask ^= (mask & 0x33) << 2
                mask ^= (mask & 0xCC) << 6
                mask ^= (mask & 0x3300) << 2
            }
            else
            {
                mask ^= (mask & 0x03) << 2
                if blocks == 8
                {
                    mask ^= (mask & 0x0C) << 2
                    mask ^= (mask & 0x30) << 2
                }
            }
        }
        else if .state == 2
        {
            mask ^= (1_u32 << blocks) - 1
        }

        .observe(mask, blocks)
        return mask
    }

    #[Swag.Inline]
    mtd observe(mask, blocks: u32)
    {
        let count = cast(s32, Swag.countOnes(mask) * (16 / blocks))
        .ones  = Math.clamp(.ones + count - 3, -16, 15)
        .zeros = Math.clamp(.zeros + 13 - count, -16, 15)
        if .ones < 0
        {
            .state = .ones < .zeros ? 1 : 2
        }
        else
        {
            .state = .zeros < 0 ? 2 : 0
        }
    }
}

internal struct HighMacroblock
{
    pattern:      [16]u32
    active:       [4]u32
    coefficients: [4][16][16]s32
}

internal enum HighPrediction
{
    Left
    Above
    None
}

// Select the scan with predicted quantized LP coefficients, as used by JPEG XR writers.
internal func highPredictor(low: *const ([4][16]s64), plane: *const PlaneHeader)->HighPrediction
{
    let luma        = ref (deref low)[0]
    var horizontal  = (Math.abs((deref luma)[1]) + Math.abs((deref luma)[2]) + Math.abs((deref luma)[3]))
    var vertical    = (Math.abs((deref luma)[4]) + Math.abs((deref luma)[8]) + Math.abs((deref luma)[12]))
    let chromaCount = plane.model == .Channels ? 1_u8 : Math.min(plane.channels, 3_u8)
    for component in 1 until chromaCount
    {
        let chroma = ref (deref low)[component]
        horizontal += Math.abs((deref chroma)[1])
        vertical   += Math.abs((deref chroma)[subsampled(plane.model) ? 2 : 4])
        if plane.model == .Yuv422
        {
            horizontal += Math.abs((deref chroma)[5])
            vertical   += Math.abs((deref chroma)[6])
        }
    }

    return horizontal * 4 < vertical ? .Left : vertical * 4 < horizontal ? .Above : .None
}

internal struct HighContext
{
    levels:     RunLevels
    model:      CoefficientModel
    scans:      [2]ScanOrder
    groupCount: BinaryVlc
    blockCount: BinaryVlc
    patterns:   [2]PatternModel
}

private func refineHigh(input: *BitInput, values: *[16]s64, bits, trim: u32)
{
    let flexBits = bits > trim ? bits - trim : 0
    for index in 1 until 16
    {
        let slot  = Transpose[index]
        let value = (deref values)[slot]
        var fraction: s64
        if flexBits
        {
            fraction = cast(s64, input.entropy(flexBits))
            if fraction and (value < 0 or (not value and (input.entropyFlag())))
            {
                fraction = -fraction
            }
        }

        (deref values)[slot] = (value << bits) + (fraction << trim)
    }
}

internal impl HighContext
{
    mtd reset()
    {
        .model.reset(2)
        .scans[0].reset(false)
        .scans[1].reset(true)
    }

    mtd decodePattern(input: *BitInput, output: *[16]u32, left, above: maybe *const ([16]u32), plane: *const PlaneHeader)
    {
        let joint         = plane.model == .Yuv444 or subsampled(plane.model)
        let encodedPlanes = joint ? 1_u8 : plane.channels
        for encoded in encodedPlanes
        {
            let group = readVlc!{4}(input, GroupLookup[.groupCount.table])
            .groupCount.score += GroupDelta[group]
            let selected = refinePattern(input, group)
            for groupIndex in 4
            {
                if not ((selected >> groupIndex) & 1)
                {
                    continue
                }

                var count, chroma: u32
                if not joint
                {
                    let code = readVlc!{4}(input, GroupLookup[.blockCount.table])
                    .blockCount.score += GroupDelta[code]
                    count = code + 1
                }
                else
                {
                    let code = readVlc!{7}(input, ColorLookup[.blockCount.table])
                    .blockCount.score += ColorDelta[code]
                    count = code + 1
                    if count >= 6
                    {
                        chroma = 1 + (readVlc!{2}(input, ThreeLookup))
                        if count >= 9
                        {
                            count += readVlc!{2}(input, ThreeLookup)
                        }

                        count -= 6
                    }
                }

                let index = PatternStart[count] + (input.entropy(PatternExtraBits[count]))
                (deref output)[encoded] |= BlockPatterns[index] << (groupIndex * 4)
                for component in 1 until plane.channels
                {
                    if (chroma >> (component - 1)) & 1
                    {
                        switch plane.model
                        {
                        case .Yuv420:
                            (deref output)[component] |= 1_u32 << groupIndex

                        case .Yuv422:
                            let mask = Chroma422Shifts[readVlc!{2}(input, ThreeLookup) + 1]
                            (deref output)[component] |= mask << Chroma422Shifts[groupIndex]

                        default:
                            let code = readVlc!{3}(input, ChromaLookup)
                            let mask = refinePattern(input, code + 1)
                            (deref output)[component] |= mask << (groupIndex * 4)
                        }
                    }
                }
            }
        }

        for component in plane.channels
        {
            let blocks   = blockColumns(plane.model, component) * blockRows(plane.model, component)
            let upperBit = blocks == 16 ? 10 : blocks == 8 ? 6 : 2
            let leftBit  = blocks == 16 ? 5 : 1
            let seed     = left ? ((deref left)[component] >> leftBit) & 1 : above ? ((deref above)[component] >> upperBit) & 1 : 1_u32
            let context  = component ? 1 : 0
            (deref output)[component] = .patterns[context].predict((deref output)[component], seed, blocks)
        }
    }

    mtd decode(input: *BitInput, flex: maybe *BitInput, plane: *const PlaneHeader, block: *HighMacroblock, prediction: HighPrediction, steps: [4]s64, trim: u32, reset, adapt: bool) fail
    {
        if reset
        {
            .scans[0].resetTotals()
            .scans[1].resetTotals()
        }

        let scan = ref .scans[prediction == .Above ? 1 : 0]
        var count: [2]u32
        for component in plane.channels
        {
            let group         = component ? 1_u32 : 0_u32
            let bits          = .model.bits[group]
            let effectiveTrim = flex ? trim : bits
            let refinement    = flex ? flex : input
            let keep          = component < retainedChannels(plane)
            let step          = keep ? steps[component] : 1_s64
            let direct        = keep and bits <= effectiveTrim
            let quantizer     = direct ? step << bits : step
            let bound         = 0x7FFFFFFF_s64 / quantizer
            let blocks        = ref block.coefficients[keep ? component : 0]
            let pattern       = block.pattern[component]
            let width         = blockColumns(plane.model, component)
            let blockCount    = width * blockRows(plane.model, component)
            for encodedIndex in blockCount
            {
                let nonzero = ((pattern >> encodedIndex) & 1) != 0
                if not nonzero and bits <= effectiveTrim
                {
                    continue
                }

                let index = width == 4 ? BlockOrder[encodedIndex] : encodedIndex
                if direct
                {
                    count[group] += try .levels.decode!{true, s32}(input, group, 1, scan, ref (deref blocks)[index], quantizer, bound)
                    block.active[component] |= 1_u32 << index
                    continue
                }

                var values: [16]s64
                if nonzero
                {
                    let decoded = try .levels.decode!{true}(input, group, 1, scan, ref values)
                    count[group] += decoded
                }

                if bits
                {
                    refineHigh(refinement, ref values, bits, effectiveTrim)
                }

                if not keep
                {
                    continue
                }

                block.active[component] |= 1_u32 << index
                for coefficient in 1 until 16
                {
                    let value = values[coefficient]
                    if value < -bound or value > bound
                    {
                        fail InvalidFormatError{"JPEG XR highpass coefficient exceeds the supported range"}
                    }

                    (deref blocks)[index][coefficient] = cast(s32, value * step)
                }
            }

            if keep and prediction != .None
            {
                let horizontal = prediction == .Left
                let stride     = horizontal ? 1 : width
                let start      = horizontal ? 1 : width
                for index in start until blockCount
                {
                    if horizontal and (index & (width - 1)) == 0
                    {
                        continue
                    }

                    for axis in 1 until 4
                    {
                        let offset    = axis * (horizontal ? 4 : 1)
                        let predicted = cast(s64, (deref blocks)[index][offset]) + (deref blocks)[index - stride][offset]
                        if predicted < -0x7FFFFFFF_s64 or predicted > 0x7FFFFFFF_s64
                        {
                            fail InvalidFormatError{"JPEG XR predicted highpass coefficient exceeds the supported range"}
                        }

                        (deref blocks)[index][offset] = cast(s32, predicted)
                        if predicted
                        {
                            block.active[component] |= 1_u32 << index
                        }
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

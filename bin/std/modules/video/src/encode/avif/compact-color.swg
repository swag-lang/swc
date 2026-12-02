#global namespace Avif
#global internal

using Core, Core.Errors

private struct PaletteMoment
{
    count:   u32
    blue:    u32
    red:     u32
    squares: u32
    error:   u32
    mean:    u16
}

private struct ColorCandidate
{
    error:   u32
    bits:    u32
    values:  [8] u16
}

private struct ColorPlan
{
    count:      u32
    used:       u32
    candidates: [8] ColorCandidate
    indexes:    [64] u8
}

private const RateScale = 256_u32
private const DistortionScale = 64_u32

// The contribution n * log2(n) in 1/256-bit units for an 8×8 block.
private const EntropyTerms: [65] u32 = [
    0, 0, 512, 1217, 2048, 2972, 3971, 5031, 6144, 7304, 8504, 9742,
    11013, 12315, 13646, 15002, 16384, 17789, 19215, 20662, 22128, 23613, 25116, 26635,
    28170, 29721, 31286, 32866, 34459, 36066, 37685, 39317, 40960, 42615, 44281, 45958,
    47646, 49344, 51052, 52769, 54497, 56233, 57978, 59732, 61495, 63266, 65045, 66833,
    68628, 70431, 72241, 74059, 75884, 77716, 79556, 81402, 83254, 85114, 86979, 88851,
    90730, 92614, 94505, 96402, 98304,
]

private func buildMeanReciprocals()->[65] u32
{
    var result: [65] u32
    for count in 1 until 65
    {
        result[count] = cast(u32, ((1_u64 << 24) + count - 1) / count)
    }
    return result
}

private const MeanReciprocals = #run buildMeanReciprocals()

#[Swag.Inline]
private func roundMean(total, count: u32)->u32
{
    // The numerator is at most 64 * 255 + 32. In this range the rounded-up
    // reciprocal has less error than the closest nonzero division remainder.
    return cast(u32, (cast(u64, total + count / 2) * MeanReciprocals[count]) >> 24)
}

#[Swag.Inline]
private func fitMean(group: *PaletteMoment)
{
    let blue = roundMean(group.blue, group.count)
    let red  = roundMean(group.red, group.count)
    group.mean = cast(u16, (blue << 8) | red)
    group.error = group.squares + (blue * blue + red * red) * group.count -
                  2 * (blue * group.blue + red * group.red)
}

#[Swag.Inline]
private func mergedMoment(first, second: const *PaletteMoment)->PaletteMoment
{
    var sum = PaletteMoment{count: first.count + second.count, blue: first.blue + second.blue,
                            red: first.red + second.red, squares: first.squares + second.squares}
    fitMean(&sum)
    return sum
}

private func makeColorPlan(plan: *ColorPlan, samples: const [*] u16, palette: const [*] u16,
                           map: const [*] u8, colors, paletteCost: u32)->u32
{
    var moments: [8] PaletteMoment
    var originalError: u32
    for index in 64
    {
        let source = samples[index]
        let token  = map[index]
        let prior  = palette[token]
        let blue = cast(u32, source >> 8)
        let red  = cast(u32, source & 255)
        let deltaBlue = cast(s32, blue) - cast(s32, prior >> 8)
        let deltaRed  = cast(s32, red) - cast(s32, prior & 255)
        originalError += cast(u32, deltaBlue * deltaBlue + deltaRed * deltaRed)
        let moment = &moments[token]
        moment.count   += 1
        moment.blue    += blue
        moment.red     += red
        moment.squares += blue * blue + red * red
    }

    var active, entropy, error: u32
    var representatives: [8] u8
    for index in colors
    {
        representatives[index] = cast(u8, index)
        let group = &moments[index]
        if group.count
        {
            active += 1
            plan.used |= 1_u32 << index
            fitMean(group)
            error += group.error
            entropy += EntropyTerms[group.count]
        }
    }
    let mapRate = 384 * RateScale - entropy
    plan.count = 1
    plan.candidates[0].error = originalError
    plan.candidates[0].bits = mapRate + Math.max(active, 2) * paletteCost
    Memory.copy(plan.candidates[0].values, palette, 8 * #sizeof(u16))
    Memory.copy(plan.indexes, map, 64)
    if not originalError or active < 2
    {
        return originalError
    }

    // Keep the increase in squared error for each pair of color groups.
    // Only the merged group's pairs need to be updated after each merge.
    var penalties: [8][8] u32
    for first in colors where moments[first].count
    {
        for second in first + 1 until colors where moments[second].count
        {
            let merged = mergedMoment(&moments[first], &moments[second])
            penalties[first][second] = merged.error - moments[first].error - moments[second].error
        }
    }
    while true
    {
        let choice = &plan.candidates[plan.count]
        choice.error = error
        choice.bits  = 384 * RateScale - entropy + active * paletteCost
        for index in colors
        {
            choice.values[index] = moments[representatives[index]].mean
        }
        plan.count += 1
        if active == 2
        {
            break
        }

        var first, second: u32
        var penalty = 0xFFFFFFFF_u32
        for i in colors where moments[i].count
        {
            for j in i + 1 until colors where moments[j].count
            {
                let cost = penalties[i][j]
                if cost < penalty
                {
                    penalty = cost
                    first = cast(u32, i)
                    second = cast(u32, j)
                }
            }
        }

        let before = EntropyTerms[moments[first].count] + EntropyTerms[moments[second].count]
        moments[first] = mergedMoment(&moments[first], &moments[second])
        moments[second].count = 0
        entropy = entropy - before + EntropyTerms[moments[first].count]
        error += penalty
        active -= 1
        for index in colors
        {
            if representatives[index] == second
            {
                representatives[index] = cast(u8, first)
            }
            if index != first and moments[index].count
            {
                let merged = mergedMoment(&moments[first], &moments[index])
                let cost   = merged.error - moments[first].error - moments[index].error
                penalties[Math.min(index, first)][Math.max(index, first)] = cost
            }
        }
    }
    return originalError
}

#[Swag.Inline]
private func selectCandidate(plan: const *ColorPlan, weight: u32)->const *ColorCandidate
{
    var selected = &plan.candidates[0]
    var best = cast(u64, selected.bits) * DistortionScale + cast(u64, selected.error) * weight
    for index in 1 until plan.count
    {
        let candidate = &plan.candidates[index]
        let score = cast(u64, candidate.bits) * DistortionScale + cast(u64, candidate.error) * weight
        if score < best or (score == best and candidate.error < selected.error)
        {
            best = score
            selected = candidate
        }
    }
    return selected
}

private func totalDistortion(plans: const [..] ColorPlan, weight: u32)->u64
{
    var error: u64
    for index in plans.count
    {
        error += selectCandidate(&plans[index], weight).error
    }
    return error
}

private func selectDistortionWeight(plans: const [..] ColorPlan, maximum: u64)->u32
{
    if totalDistortion(plans, 0) <= maximum
    {
        return 0
    }
    // At this upper bound, one unit of squared error costs more than
    // the largest possible difference between two block rate estimates.
    const MaximumWeight = 1_u32 << 24
    var low = 0_u32
    var high = 1_u32
    while high < MaximumWeight and totalDistortion(plans, high) > maximum
    {
        high *= 2
    }
    while high - low > 1
    {
        let middle = (low + high) / 2
        if totalDistortion(plans, middle) <= maximum
        {
            high = middle
        }
        else
        {
            low = middle
        }
    }
    return high
}

// A chosen candidate maps the prior colors to at most eight new values.
// Sort and number those values directly without reconstructing the pixels.
private func(Chroma: bool) remapCompactColors(plan: const *ColorPlan, candidate: const *ColorCandidate,
                                               values: [*] u16, indexes: [*] u8)->u32
{
    var count: u32
    for index in 8 where plan.used & (1_u32 << index)
    {
        let value = candidate.values[index]
        var position: u32
        while position < count and values[position] < value
        {
            position += 1
        }
        if position < count and values[position] == value
        {
            continue
        }
        for var write = count; write > position; write -= 1
        {
            values[write] = values[write - 1]
        }
        values[position] = value
        count += 1
    }
    if count == 1
    {
        let value = values[0]
        let other = Chroma ? value ^ 1_u16 : value ? value - 1 : 1
        values[0] = Math.min(value, other)
        values[1] = Math.max(value, other)
        count = 2
    }
    var table: [8] u8
    for index in 8 where plan.used & (1_u32 << index)
    {
        let value = candidate.values[index]
        var color: u32
        while values[color] != value
        {
            color += 1
        }
        table[index] = cast(u8, color)
    }
    for index in 64
    {
        indexes[index] = table[plan.indexes[index]]
    }
    return count
}

func buildCompactBlock(block: *EncodedPaletteBlock, green, color: const *ColorPlan, weight: u32)
{
    var values: [8] u16
    block.luma.count = remapCompactColors!{false}(green, selectCandidate(green, weight), values, block.lumaMap)
    for i in block.luma.count
    {
        block.luma.samples[i] = cast(u8, values[i])
    }
    block.chroma.u.count = remapCompactColors!{true}(color, selectCandidate(color, weight), values, block.chromaMap)
    for i in block.chroma.u.count
    {
        block.chroma.u.samples[i] = cast(u8, values[i] >> 8)
        block.chroma.v[i] = cast(u8, values[i] & 255)
    }
}

func encodeCompactAv1(width, height: u32, pixels: const [..] u8, bottomUp = false)->Array!{u8} fail
{
    if width < 8 or height < 8 or not supportsPicture(width, height) or pixels.count != width * height * 3
    {
        return try encodeAv1!{true, true}(width, height, pixels, bottomUp)
    }
    let blockRows = height / 8
    let blockColumns = width / 8
    var plans: Array!{ColorPlan}
    plans.resize(blockRows * blockColumns * 2)
    var walker = TileWriter{width: width, height: height, pixels: pixels, bottomUp: bottomUp}
    var budget: u64
    for row in blockRows
    {
        for column in blockColumns
        {
            let offset = (row * blockColumns + column) * 2
            var luma: [64] u8
            var pairs: [64] u16
            var yMap, uvMap: [64] u8
            walker.readBlock!{true}(cast(u32, column) * 8, cast(u32, row) * 8, luma, pairs)
            let palette = makePalette(luma)
            mapPalette(&palette, luma, yMap)
            let chroma = makeChromaPalette(pairs, uvMap)
            var ySamples: [64] u16
            var yColors, uvColors: [8] u16
            for index in 64
            {
                ySamples[index] = luma[index]
            }
            for i in 8
            {
                yColors[i]  = palette.samples[i]
                uvColors[i] = (cast(u16, chroma.u.samples[i]) << 8) | chroma.v[i]
            }
            budget += makeColorPlan(&plans[offset], ySamples, yColors, yMap, palette.count, 5 * RateScale)
            budget += makeColorPlan(&plans[offset + 1], pairs, uvColors, uvMap, chroma.u.count, 12 * RateScale)
        }
    }
    if not budget
    {
        return try encodeAv1!{true, true}(width, height, pixels, bottomUp)
    }

    walker.compactPlans = plans.toSlice()
    walker.compactWeight = selectDistortionWeight(plans.toSlice(), budget)
    walker.paddedWidth = (width + 7) & ~7_u32
    walker.paddedHeight = (height + 7) & ~7_u32
    return finishAv1!{true, true, true}(&walker)
}

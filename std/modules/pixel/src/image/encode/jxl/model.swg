//! Role: Builds the lossless JPEG XL modular encoder's residual code lengths.

#global #[Swag.StrictSafety]
#global namespace Jxl
#global private

using Swag, Core

const LiteralTokens   = 11
const ResidualBias    = 510
const ResidualWords   = 1021
const RunBase         = 16
const RunCodes        = 19
const WideTokens      = 19
const WideRunBase     = 32
const MaximumAlphabet = WideRunBase + RunCodes

internal struct EncodeModel
{
    lengths:  [MaximumAlphabet] u8
    prefixes: [MaximumAlphabet] u32
    words:    [ResidualWords] u32
    alphabet, runBase: u32
    runs:     bool
}

internal struct EncodeModels
{
    tables: [4] EncodeModel
    count:  u32
    runs:   bool
}

#[Swag.Inline]
internal func residual(current, left, top, diagonal: s32)->s32
{
    return current - Math.clamp(left + top - diagonal, Math.min(left, top), Math.max(left, top))
}

#[Swag.Inline]
func sampleResidual!{T}(row, preceding: [..] const T, position, stride: u32, hasLeft, hasTop: bool)->s32
{
    let sample = cast(s32, row[position])
    let top    = hasTop ? cast(s32, preceding[position]) : 0_s32
    let left   = hasLeft ? cast(s32, row[position - stride]) : top
    if not hasTop or not hasLeft
    {
        return sample - left
    }

    return residual(sample, left, top, cast(s32, preceding[position - stride]))
}

#[Swag.Inline]
internal func colorComponents!{T}(pixel: [..] const T, red, blue: u32)->[3] s32
{
    let r        = cast(s32, pixel[red])
    let g        = cast(s32, pixel[1])
    let b        = cast(s32, pixel[blue])
    let orange   = r - b
    let midpoint = b + (orange >> 1)
    let green    = g - midpoint
    return [midpoint + (green >> 1), orange, green]
}

#[Swag.Inline]
func zigzag(delta: s32)->u32 => cast(u32, delta < 0 ? -2 * delta - 1 : 2 * delta)

#[Swag.Inline]
internal func residualToken(value: u32)->u32 => 32 - Math.leadingZeros(value)

struct SampleRuns
{
    counts: [WideTokens][GroupSide + 1] u32
}

#[Swag.Inline]
func recordRun(statistics: *SampleRuns, sample: s32, count: u32)
{
    if count
    {
        statistics.counts[residualToken(zigzag(sample))][count] += 1
    }
}

// Copies samples of a row, counted from the top of a picture. `first` is the position of the first one in its row.
internal func copyRow!{T}(image: *const Image, y: u32, first: u64, target: [..] T)
{
    let start = cast(u64, cast(u32, image.height) - 1 - y) * cast(u64, image.rowStride) + first * #sizeof(T)
    let bytes = Slice.asMutableBytes(target)
    Slice.copy(bytes, image.pixels.toSlice()[start to][until bytes.count])
}

func sampleRuns!{T}(image: *const Image, channels: u32, statistics: *[4] SampleRuns)
{
    let width   = cast(u32, image.width)
    let height  = cast(u32, image.height)
    let color   = channels >= 3
    let swapped = image.pixelFormat == PixelFormat.BGR8 or image.pixelFormat == PixelFormat.BGRA8
    let red     = swapped ? 2_u32 : 0_u32
    let blue    = 2 - red
    let step    = Math.clamp(height / 32, 1_u32, 16_u32)
    var rows: [2] Array!{T}
    rows[0].resizeUninitialized(cast(u64, width) * channels)
    rows[1].resizeUninitialized(cast(u64, width) * channels)
    var y: u32
    while y < height
    {
        let localY = y % GroupSide
        copyRow!{T}(image, y, 0, rows[0].toSlice())
        if localY
        {
            copyRow!{T}(image, y - 1, 0, rows[1].toSlice())
        }

        let row       = rows[0].toSlice()
        let preceding = rows[1].toSlice()
        var start: u32
        while start < width
        {
            let count = Math.min(GroupSide, width - start)
            var last:  [4] s32
            var spans: [4] u32
            for x in count
            {
                let position = (start + x) * channels
                let hasLeft  = x != 0
                let hasTop   = localY != 0
                var deltas: [4] s32
                if color
                {
                    let value    = colorComponents!{T}(row[position to], red, blue)
                    let top      = hasTop ? colorComponents!{T}(preceding[position to], red, blue) : [0_s32, 0, 0]
                    let left     = hasLeft ? colorComponents!{T}(row[position - channels to], red, blue) : top
                    let diagonal = hasLeft and hasTop ? colorComponents!{T}(preceding[position - channels to], red, blue) : left
                    for c in 3
                    {
                        deltas[c] = residual(value[c], left[c], hasTop ? top[c] : left[c], diagonal[c])
                    }
                }

                for c in (color ? 3_u32 : 0_u32) until channels
                {
                    deltas[c] = sampleResidual!{T}(row, preceding, position + c, channels, hasLeft, hasTop)
                }

                for c in channels
                {
                    if last[c] != deltas[c]
                    {
                        recordRun(ref (deref statistics)[c], last[c], spans[c])
                        last[c]  = deltas[c]
                        spans[c] = 0
                    }

                    spans[c] += 1
                }
            }

            for c in channels
            {
                recordRun(ref (deref statistics)[c], last[c], spans[c])
            }

            start += count
        }

        y += step
    }
}

func makeWeights(statistics: *const SampleRuns, runs, wide: bool)->[MaximumAlphabet] u64
{
    var weights: #returntype
    for i in MaximumAlphabet
    {
        weights[i] = 1
    }

    let runBase  = wide ? WideRunBase : RunBase
    let literals = wide ? WideTokens : LiteralTokens
    for token in literals
    {
        for span in 1_u32 to GroupSide
        {
            let copies = statistics.counts[token][span]
            if runs and span >= 7
            {
                weights[token] += copies
                weights[runBase + residualToken(span - 4)] += copies
            }
            else
            {
                weights[token] += cast(u64, copies) * span
            }
        }
    }

    return weights
}

func buildModel(frequency: *const ([MaximumAlphabet] u64), useRuns, wide: bool)->EncodeModel
{
    const MaximumNodes = MaximumAlphabet * 2 - 1
    let runBase  = wide ? WideRunBase : RunBase
    let literals = wide ? WideTokens : LiteralTokens
    let alphabet = cast(u32, useRuns ? runBase + RunCodes : literals)
    let nodes    = 2 * alphabet - 1
    var weights: [MaximumNodes] u64
    var parents: [MaximumNodes] u32
    for i in alphabet
    {
        weights[i] = (deref frequency)[i]
    }

    for next in alphabet until nodes
    {
        var a = next
        var b = next
        for index in next where weights[index]
        {
            if a == next or weights[index] < weights[a]
            {
                b = a
                a = index
            }
            else if b == next or weights[index] < weights[b]
            {
                b = index
            }
        }

        weights[next] = weights[a] + weights[b]
        weights[a]    = 0
        weights[b]    = 0
        parents[a]    = next
        parents[b]    = next
    }

    var model = EncodeModel{alphabet: alphabet, runBase: runBase, runs: useRuns}
    var maximum: u32
    for symbol in alphabet
    {
        var at = symbol
        var length: u8
        while at != nodes - 1
        {
            at     = parents[at]
            length += 1
        }

        model.lengths[symbol] = length
        maximum = Math.max(maximum, length)
    }

    if maximum > MaximumPrefixBits
    {
        let width = 32 - Math.leadingZeros(alphabet - 1)
        let short = (1_u32 << width) - alphabet
        for symbol in alphabet
        {
            model.lengths[symbol] = cast(u8, width - cast(u32, symbol < short))
        }
    }

    var counts: [MaximumPrefixBits + 1] u32
    for symbol in alphabet
    {
        counts[model.lengths[symbol]] += 1
    }

    var next: [MaximumPrefixBits + 1] u32
    for width in 1 to MaximumPrefixBits
    {
        next[width] = (next[width - 1] + counts[width - 1]) << 1
    }

    for symbol in alphabet
    {
        let n = model.lengths[symbol]
        model.prefixes[symbol] = cast(u32, Math.reverse(cast(u16, next[n]))) >> (16 - n)
        next[n] += 1
    }

    if not wide
    {
        for value in ResidualWords
        {
            let index = unzigzag(cast(u32, value)) + ResidualBias
            model.words[index] = cast(u32, prefixWord(ref model, cast(u32, value)))
        }
    }

    return model
}

#[Swag.Inline]
func prefixWord(model: *const EncodeModel, value: u32)->u64
{
    let token     = residualToken(value)
    let codeWidth = cast(u32, model.lengths[token])
    let extra     = token ? token - 1 : 0_u32
    let suffix    = token ? value - (1_u32 << extra) : 0_u32
    let word      = (suffix << codeWidth) | model.prefixes[token]
    return (cast(u64, word) << 6) | (codeWidth + extra)
}

#[Swag.Inline]
internal func writeWord!{T}(model: *const EncodeModel, delta: s32)->u64
{
    return T == u8 ? cast(u64, model.words[delta + ResidualBias]) : prefixWord(model, zigzag(delta))
}

func estimateModel(statistics: *const SampleRuns, model: *const EncodeModel)->u64
{
    var bits     = 47_u64 + 4 * model.alphabet
    let literals = model.runBase == WideRunBase ? WideTokens : LiteralTokens
    for token in literals
    {
        let width = cast(u32, model.lengths[token]) + (token ? cast(u32, token - 1) : 0_u32)
        for span in 1_u32 to GroupSide
        {
            let copies = statistics.counts[token][span]
            var cost   = span * width
            if model.runs and span >= 4
            {
                let run   = residualToken(span - 4)
                let extra = run ? run - 1 : 0_u32
                cost = Math.min(cost, width + model.lengths[model.runBase + run] + extra)
            }

            bits += cast(u64, copies) * cost
        }
    }

    return bits
}

func selectModels(statistics: *const ([4] SampleRuns), count: u32, allowRuns, wide: bool, score: *u64)->EncodeModels
{
    var result     = EncodeModels{count: count}
    var compressed = EncodeModels{count: count, runs: true}
    var directCost: u64
    var runCost    = 33_u64     // LZ parameters and the one-symbol distance code.
    for c in count
    {
        let literalWeights = makeWeights(ref (deref statistics)[c], false, wide)
        result.tables[c] = buildModel(ref literalWeights, false, wide)
        directCost       += estimateModel(ref (deref statistics)[c], ref result.tables[c])
        if allowRuns
        {
            let runWeights = makeWeights(ref (deref statistics)[c], true, wide)
            compressed.tables[c] = buildModel(ref runWeights, true, wide)
            runCost += estimateModel(ref (deref statistics)[c], ref compressed.tables[c])
        }
    }

    if allowRuns and runCost < directCost
    {
        deref score = runCost
        return compressed
    }

    deref score = directCost
    return result
}

internal func makeModels!{T}(image: *const Image, channels: u32)->EncodeModels
{
    var statistics: [4] SampleRuns
    sampleRuns!{T}(image, channels, ref statistics)
    const Wide     = T == u16
    const Literals = Wide ? WideTokens : LiteralTokens
    var shared: [4] SampleRuns
    shared[0] = statistics[0]
    for c in 1 until channels
    {
        for token in Literals
        {
            for span in 1_u32 to GroupSide
            {
                shared[0].counts[token][span] += statistics[c].counts[token][span]
            }
        }
    }

    let area      = cast(u64, image.width) * cast(u64, image.height)
    let allowRuns = area >= 1024
    var commonBits: u64
    let common    = selectModels(ref shared, 1, allowRuns, Wide, ref commonBits)
    if channels > 1 and area >= 256
    {
        var planeBits: u64
        let perPlane = selectModels(ref statistics, channels, allowRuns, Wide, ref planeBits)

        // Account for the three split nodes and the expanded context map.
        if planeBits + 68 < commonBits
        {
            return perPlane
        }
    }

    return common
}

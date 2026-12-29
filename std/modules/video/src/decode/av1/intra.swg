//! Format: AV1 intra prediction.
//! Role: Prepares the edges of a transform block and predicts its samples from them.
//
#global namespace Av1
#global internal

using Core, Core.Math

// Numbered as in the format. A chroma block coded from luma is predicted with `Dc` first, then goes
// through [[addChromaFromLuma]].
enum IntraMode: u8
{
    Dc
    Vertical
    Horizontal
    D45
    D135
    D113
    D157
    D203
    D67
    Smooth
    SmoothVertical
    SmoothHorizontal
    Paeth
}

// One transform block to predict. Positions and sizes count samples of the plane.
struct IntraBlock
{
    column:          u32
    row:             u32
    lastColumn:      u32     // The last one the frame codes in this plane, whole 4x4 luma units included.
    lastRow:         u32
    widthLog2:       u32     // From 2 to 6.
    heightLog2:      u32
    bitDepth:        u32
    mode:            IntraMode
    recursive:       bool     // Predicts with the recursive filter `recursiveMode` instead of `mode`.
    recursiveMode:   u8       // From 0 to 4.
    angleDelta:      s8       // Steps of three degrees, from -3 to 3, for the directional modes.
    haveAbove:       bool     // The four sides whose samples are decoded and may be used.
    haveLeft:        bool
    haveAboveRight:  bool
    haveBelowLeft:   bool
    filterEdges:     bool     // The sequence enables the intra edge filter.
    smoothNeighbour: bool     // The block above or the one on the left uses a smooth mode.
}

// Samples before the corner of an edge and after its end, that whole vectors may touch.
private const EdgeMargin = 16_u32
private const EdgeEnd    = 96_u32

// The two edges of a block, whose entry `EdgeMargin` is the first sample beside the block and the one
// before it the corner. The storage holds words for deep samples and bytes otherwise.
struct IntraScratch
{
    above:  [EdgeMargin + 128 + EdgeEnd] u16
    left:   [EdgeMargin + 128 + EdgeEnd] u16
    turned: [64 * 64] u16     // A block whose rows and columns are exchanged.
}

// Collects both edges of a block. Missing samples repeat the nearest known one, or a neutral value.
private func prepareEdges!{T}(above, left: [*] T, plane: [*] const T, stride: u32, block: *const IntraBlock)
{
    let width  = 1_u32 << block.widthLog2
    let height = 1_u32 << block.heightLog2
    let origin = plane + cast(u64, block.row) * stride + block.column
    let middle = 1_u32 << (block.bitDepth - 1)
    let count  = width + height
    let before = origin - stride

    if block.haveAbove
    {
        let reach    = min(count, block.haveAboveRight ? 2 * width : width)
        let inFrame  = block.lastColumn >= block.column ? block.lastColumn - block.column + 1 : 1_u32
        let readable = min(reach, inFrame)
        Memory.copy(above, before, readable * #sizeof(T))
        fillSamples!{T}(Swag.makeSlice(above + readable, count - readable), before[readable - 1])
    }
    else
    {
        fillSamples!{T}(Swag.makeSlice(above, count), block.haveLeft ? (origin - 1)[0] : cast(T, middle - 1))
    }

    if block.haveLeft
    {
        let reach    = min(count, block.haveBelowLeft ? 2 * height : height)
        let inFrame  = block.lastRow >= block.row ? block.lastRow - block.row + 1 : 1_u32
        let readable = min(reach, inFrame)
        var source   = origin - 1
        for index in readable
        {
            left[index] = source[0]
            source      += stride
        }

        fillSamples!{T}(Swag.makeSlice(left + readable, count - readable), left[readable - 1])
    }
    else
    {
        fillSamples!{T}(Swag.makeSlice(left, count), block.haveAbove ? before[0] : cast(T, middle + 1))
    }

    var corner = cast(T, middle)
    if block.haveAbove
    {
        corner = block.haveLeft ? (before - 1)[0] : before[0]
    }
    else if block.haveLeft
    {
        corner = (origin - 1)[0]
    }

    (above - 1)[0] = corner
    (left - 1)[0]  = corner
}

private func predictDc!{T}(destination: [*] T, stride: u32, above, left: [*] const T, block: *const IntraBlock)
{
    let width  = 1_u32 << block.widthLog2
    let height = 1_u32 << block.heightLog2
    var sum    = 0_u32
    var count  = 0_u32
    if block.haveAbove
    {
        for index in width
        {
            sum += above[index]
        }

        count += width
    }

    if block.haveLeft
    {
        for index in height
        {
            sum += left[index]
        }

        count += height
    }

    let value = count ? (sum + (count >> 1)) / count : 1_u32 << (block.bitDepth - 1)
    for row in height
    {
        fillSamples!{T}(Swag.makeSlice(destination + cast(u64, row) * stride, width), cast(T, value))
    }
}

private func predictPaeth!{T}(destination: [*] T, stride: u32, above, left: [*] const T, width, height: u32)
{
    let corner = Simd.splatWide(cast(s16, (above - 1)[0]))
    let count  = min(width, 16_u32)
    var column = 0_u32
    while column < width
    {
        let tops   = loadLanes!{T}(above + column, count)
        let toSide = abs(tops - corner)
        for row in height
        {
            let side     = Simd.splatWide(cast(s16, left[row]))
            let toTop    = abs(side - corner)
            let toCorner = abs(tops - corner + side - corner)
            let beside   = Simd.select(toTop <= toCorner, tops, corner)
            let value    = Simd.select((toSide <= toTop) & (toSide <= toCorner), side, beside)
            storeLanes!{T}(destination + cast(u64, row) * stride + column, value, count)
        }

        column += 16
    }
}

private func predictSmooth!{T}(destination: [*] T, stride: u32, above, left: [*] const T, width, height: u32, mode: IntraMode)
{
    // Each value weighs a sample of the row above and one of the left column, plus what the opposite
    // sides add, that only changes from a row to the next.
    let across     = cast([*] const u8, SmoothWeights.buffer) + width - 4
    let down       = cast([*] const u8, SmoothWeights.buffer) + height - 4
    let right      = cast(s32, above[width - 1])
    let bottom     = cast(s32, left[height - 1])
    let vertical   = mode != .SmoothHorizontal
    let horizontal = mode != .SmoothVertical
    let shift      = vertical and horizontal ? 9_u32 : 8_u32
    let count      = min(width, 16_u32)
    var column     = 0_u32
    while column < width
    {
        let tops  = cast #bit(Simd.U16x16, loadLanes!{T}(above + column, count))
        let sides = cast #bit(Simd.U16x16, loadLanes!{u8}(across + column, count))
        let low   = cast #bit(Simd.S16x16, Simd.interleaveLow(tops, sides))
        let high  = cast #bit(Simd.S16x16, Simd.interleaveHigh(tops, sides))
        for row in height
        {
            var addend = 1_s32 << (shift - 1)
            if vertical
            {
                addend += bottom * (256 - cast(s32, down[row]))
            }

            if horizontal
            {
                addend += right * 256
            }

            let weights = pairLanes(vertical ? cast(s32, down[row]) : 0_s32, horizontal ? cast(s32, left[row]) - right : 0_s32)
            let value   = roundLanes(Simd.mulAddPairs(low, weights), Simd.mulAddPairs(high, weights), {addend, shift})
            storeLanes!{T}(destination + cast(u64, row) * stride + column, value, count)
        }

        column += 16
    }
}

// Predicts cells of four by two samples, each from the cells above and on its left.
private func predictRecursive!{T}(destination: [*] T, stride: u32, above, left: [*] const T, width, height, mode, bitDepth: u32)
{
    let maximum = maximumSample!{T}(bitDepth)
    let taps    = cast([*] const s8, RecursiveTaps.buffer) + mode * 56

    // The taps of two known samples at a time, for the eight samples of a cell.
    var weights: [4] Simd.S16x16
    for pair in 4_u32
    {
        var words: [16] s16
        for sample in 8_u32
        {
            words[2 * sample]     = taps[sample * 7 + 2 * pair]
            words[2 * sample + 1] = pair == 3 ? 0_s16 : cast(s16, taps[sample * 7 + 2 * pair + 1])
        }

        weights[pair] = Simd.loadWide(words.buffer)
    }

    for cell in height / 2
    {
        let line   = destination + cast(u64, cell) * 2 * stride
        let before = cell ? line - stride : above

        // The corner of the first cell of a line lies on the left edge.
        var corner = cast(s32, cell ? left[cell * 2 - 1] : (above - 1)[0])
        var beside = cast(s32, left[cell * 2])
        var under  = cast(s32, left[cell * 2 + 1])
        for group in width / 4
        {
            let column = group * 4
            let known  = before + column
            let sums   = Simd.mulAddPairs(pairLanes(corner, known[0]), weights[0]) + Simd.mulAddPairs(pairLanes(known[1], known[2]), weights[1]) +
                         Simd.mulAddPairs(pairLanes(known[3], beside), weights[2]) + Simd.mulAddPairs(pairLanes(under, 0), weights[3])

            // Negative values round otherwise in the format, but all of them become 0.
            let words  = Simd.packSigned((sums + 8) >> 4)
            let values = limitLanes!{T}(Simd.join(words, words), maximum)
            corner = known[3]
            let rows = cast #bit(Simd.U64x4, values)
            storeLanes!{T}(line + column, values, 4)
            storeLanes!{T}(line + stride + column, cast #bit(Simd.S16x16, Simd.interleaveHigh(rows, rows)), 4)
            beside = line[column + 3]
            under  = line[stride + column + 3]
        }
    }
}

// The strength of the filter of an edge, by the sum of the sides of the block and the distance in
// degrees between the direction and the axis of the edge.
private func edgeStrength(sides, degrees: u32, smooth: bool)->u32
{
    if smooth
    {
        if sides <= 8
        {
            return degrees >= 64 ? 2 : (degrees >= 40 ? 1 : 0)
        }

        if sides <= 16
        {
            return degrees >= 48 ? 2 : (degrees >= 20 ? 1 : 0)
        }

        if sides <= 24
        {
            return degrees >= 4 ? 3 : 0
        }

        return 3
    }

    if sides <= 8
    {
        return degrees >= 56 ? 1 : 0
    }

    if sides <= 16
    {
        return degrees >= 40 ? 1 : 0
    }

    if sides <= 24
    {
        return degrees >= 32 ? 3 : (degrees >= 16 ? 2 : (degrees >= 8 ? 1 : 0))
    }

    if sides <= 32
    {
        return degrees >= 32 ? 3 : (degrees >= 4 ? 2 : 1)
    }

    return 3
}

// Smooths `count` samples of an edge that starts with its corner, which stays.
private func filterEdge!{T}(edge: [*] T, count, strength: u32)
{
    const Taps: [4, 3] s32 = [[16, 0, 0], [8, 4, 0], [6, 5, 0], [4, 4, 2]]
    if not strength or count < 2
    {
        return
    }

    var before = cast(s32, edge[0])     // The two samples before the filtered one, as they were.
    var last   = before
    for index in 1_u32 until count
    {
        let current = cast(s32, edge[index])
        let next    = cast(s32, edge[min(index + 1, count - 1)])
        let after   = cast(s32, edge[min(index + 2, count - 1)])
        let sum     = current * Taps[strength, 0] + (last + next) * Taps[strength, 1] + (before + after) * Taps[strength, 2]
        edge[index] = cast(T, (sum + 8) >> 4)
        before      = last
        last        = current
    }
}

// Doubles the resolution of an edge of `count` samples after its corner. The corner moves one entry back.
private func upsampleEdge!{T}(edge: [*] T, count: u32, maximum: s32)
{
    var known: [32] s32
    known[0] = (edge - 1)[0]
    for index in count + 1
    {
        known[index + 1] = (edge + index - 1)[0]
    }

    known[count + 2] = edge[count - 1]
    (edge - 2)[0]    = cast(T, known[0])
    for index in count
    {
        let sum = 9 * (known[index + 1] + known[index + 2]) - known[index] - known[index + 3]
        (edge + 2 * index - 1)[0] = cast(T, clamp((sum + 8) >> 4, 0, maximum))
        edge[2 * index] = cast(T, known[index + 2])
    }
}

private func predictDirectional!{T}(destination: [*] T, stride: u32, above, left: [*] T, block: *const IntraBlock, scratch: *IntraScratch)
{
    const Angles: [9] u8 = [0, 90, 180, 45, 135, 113, 157, 203, 67]
    let width   = 1_u32 << block.widthLog2
    let height  = 1_u32 << block.heightLog2
    let maximum = maximumSample!{T}(block.bitDepth)
    let angle   = cast(u32, cast(s32, Angles[cast(u32, block.mode)]) + 3 * block.angleDelta)
    if angle == 90
    {
        for row in height
        {
            Memory.copy(destination + cast(u64, row) * stride, above, width * #sizeof(T))
        }

        return
    }

    if angle == 180
    {
        for row in height
        {
            fillSamples!{T}(Swag.makeSlice(destination + cast(u64, row) * stride, width), left[row])
        }

        return
    }

    // An edge the direction reaches past the block continues above right or below left.
    let sides         = width + height
    let aboveExtra    = angle < 90 ? height : 0_u32
    let leftExtra     = angle > 180 ? width : 0_u32
    let aboveDegrees  = angle < 90 ? 90 - angle : angle - 90
    let leftDegrees   = angle < 180 ? 180 - angle : angle - 180
    var upsampleAbove = 0_u32
    var upsampleLeft  = 0_u32
    if block.filterEdges
    {
        if angle > 90 and angle < 180 and sides >= 24
        {
            let sum = (cast(u32, left[0]) + above[0]) * 5 + cast(u32, (above - 1)[0]) * 6
            (above - 1)[0] = cast(T, (sum + 8) >> 4)
            (left - 1)[0]  = (above - 1)[0]
        }

        if block.haveAbove
        {
            let known = min(width, block.lastColumn >= block.column ? block.lastColumn - block.column + 1 : 0_u32)
            filterEdge!{T}(above - 1, known + aboveExtra + 1, edgeStrength(sides, aboveDegrees, block.smoothNeighbour))
        }

        if block.haveLeft
        {
            let known = min(height, block.lastRow >= block.row ? block.lastRow - block.row + 1 : 0_u32)
            filterEdge!{T}(left - 1, known + leftExtra + 1, edgeStrength(sides, leftDegrees, block.smoothNeighbour))
        }

        let small = sides <= (block.smoothNeighbour ? 8_u32 : 16_u32)
        if small and aboveDegrees < 40
        {
            upsampleAbove = 1
            upsampleEdge!{T}(above, width + aboveExtra, maximum)
        }

        if small and leftDegrees < 40
        {
            upsampleLeft = 1
            upsampleEdge!{T}(left, height + leftExtra, maximum)
        }
    }

    if angle < 90
    {
        predictPastEdge!{T}(destination, stride, above, DirectionSlopes[angle], (sides - 1) << upsampleAbove, width, height, upsampleAbove)
        return
    }

    let turned = cast([*] T, scratch.turned.buffer)
    if angle > 180
    {
        predictPastEdge!{T}(turned, 64, left, DirectionSlopes[270 - angle], (sides - 1) << upsampleLeft, height, width, upsampleLeft)
        turnBlock!{T}(destination, stride, turned, width, height)
        return
    }

    // The columns that follow the left edge first, then what each row takes from the one above.
    let slopeX  = cast(s32, DirectionSlopes[180 - angle])
    let slopeY  = cast(s32, DirectionSlopes[angle - 90])
    let beside  = min(cast(u32, (cast(s32, height) * slopeX + 63) >> 6), width)
    let lines   = min(height, 16_u32)
    let columns = min(width, 16_u32)
    for column in beside
    {
        let side  = -cast(s32, column + 1) * slopeY
        let base  = side >> 6
        var start = cast(u32, max(-1 - base, 0)) & ~(lines - 1)
        while start < height
        {
            let place = (side >> cast(u8, 6 - upsampleLeft)) + cast(s32, start << upsampleLeft)
            storeLanes!{T}(turned + column * 64 + start, betweenSamples!{T}(left + place, side << cast(u8, upsampleLeft), upsampleLeft != 0), lines)
            start += lines
        }
    }

    turnBlock!{T}(destination, stride, turned, (beside + 3) & ~3_u32, height)
    const Places: Simd.S16x16 = [0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15]
    for row in height
    {
        let line     = destination + cast(u64, row) * stride
        let position = -cast(s32, row + 1) * slopeX
        let known    = cast(u32, max(-1 - (position >> 6), 0))     // The first column the row above serves.
        var column   = known & ~(columns - 1)
        while column < width
        {
            let base  = (position >> cast(u8, 6 - upsampleAbove)) + cast(s32, column << upsampleAbove)
            var value = betweenSamples!{T}(above + base, position << cast(u8, upsampleAbove), upsampleAbove != 0)
            if column < known
            {
                value = Simd.select(Places < Simd.splatWide(cast(s16, known - column)), loadLanes!{T}(line + column, columns), value)
            }

            storeLanes!{T}(line + column, value, columns)
            column += columns
        }
    }
}

// Up to sixteen values between the samples of an edge from `edge` on and their next ones, by the
// fraction in the low bits of `position`. An edge of twice the resolution gives eight, two samples apart.
#[Swag.Inline]
private func betweenSamples!{T}(edge: [*] const T, position: s32, upsampled: bool)->Simd.S16x16
{
    let weight = (position >> 1) & 31
    let first  = loadLanes!{T}(edge, 16)
    if upsampled
    {
        let words = Simd.packSigned((Simd.mulAddPairs(first, pairLanes(32 - weight, weight)) + 16) >> 5)
        return Simd.join(words, words)
    }

    return first + Swag.vecMulRoundQ15(loadLanes!{T}(edge + 1, 16) - first, Simd.splatWide(cast(s16, weight << 10)))
}

// Predicts the rows of a block that follow one edge, which goes on past its entry `last` with that value.
private func predictPastEdge!{T}(destination: [*] T, stride: u32, edge: [*] T, slope, last, width, height, upsample: u32)
{
    fillSamples!{T}(Swag.makeSlice(edge + last + 1, 82), edge[last])
    let count = min(width, 16_u32)
    for row in height
    {
        let line     = destination + cast(u64, row) * stride
        let position = (row + 1) * slope
        let base     = position >> (6 - upsample)
        if base >= last
        {
            fillSamples!{T}(Swag.makeSlice(line, width), edge[last])
            continue
        }

        var column = 0_u32
        while column < width
        {
            storeLanes!{T}(line + column, betweenSamples!{T}(edge + base + (column << upsample), cast(s32, position << upsample), upsample != 0), count)
            column += 16
        }
    }
}

// Copies a block of `width` by `height` samples from its rows of 64 columns, exchanging both.
private func turnBlock!{T}(destination: [*] T, stride: u32, turned: [*] const T, width, height: u32)
{
    let across = min(width, 8_u32)
    let down   = min(height, 8_u32)
    var column = 0_u32
    while column < width
    {
        let count = min(width - column, across)
        for group in height / down
        {
            var lines: [8] Simd.U16x8
            for index in count
            {
                lines[index] = cast #bit(Simd.U16x8, Simd.lowHalf(loadLanes!{T}(turned + (column + index) * 64 + group * down, down)))
            }

            Simd.transpose8x8(ref lines)
            for index in down
            {
                let words = cast #bit(Simd.S16x8, lines[index])
                storeLanes!{T}(destination + cast(u64, group * down + index) * stride + column, Simd.join(words, words), count)
            }
        }

        column += across
    }
}

// Predicts a transform block of the plane that starts at `plane` in place.
//
// The samples beside the block are read from the same plane as far as `block` declares them decoded.
func predictIntra!{T}(plane: [*] T, stride: u32, block: *const IntraBlock, scratch: *IntraScratch)
{
    let above       = cast([*] T, scratch.above.buffer) + EdgeMargin
    let left        = cast([*] T, scratch.left.buffer) + EdgeMargin
    let destination = plane + cast(u64, block.row) * stride + block.column
    let width       = 1_u32 << block.widthLog2
    let height      = 1_u32 << block.heightLog2
    prepareEdges!{T}(above, left, plane, stride, block)

    if block.recursive
    {
        predictRecursive!{T}(destination, stride, above, left, width, height, block.recursiveMode, block.bitDepth)
        return
    }

    switch block.mode
    {
    case .Dc:    predictDc!{T}(destination, stride, above, left, block)
    case .Paeth: predictPaeth!{T}(destination, stride, above, left, width, height)
    case .Smooth, .SmoothVertical, .SmoothHorizontal: predictSmooth!{T}(destination, stride, above, left, width, height, block.mode)
    default:     predictDirectional!{T}(destination, stride, above, left, block, scratch)
    }
}

// The luma detail a chroma block takes, in eighths of a sample around its average, 32 values a row.
struct LumaDetail
{
    values: [32 * 32] s16
}

// Gathers the detail of the luma block that covers a chroma block of `width` by `height` samples.
//
// `luma` addresses the first luma sample of the block. `knownWidth` and `knownHeight` count the luma
// samples decoded from there, in whole 4x4 units; the last ones repeat beyond.
func gatherLumaDetail!{T}(detail: *LumaDetail, luma: [*] const T, lumaStride, knownWidth, knownHeight, width, height, subsamplingX, subsamplingY: u32)
{
    let columns = clamp(knownWidth >> subsamplingX, 1_u32, width)
    let rows    = clamp(knownHeight >> subsamplingY, 1_u32, height)
    let shift   = 3 - subsamplingX - subsamplingY
    let count   = min(width, 16_u32)
    let ones    = Simd.splatWide(1_s16)
    let share   = Simd.splatWide(cast(s16, 1_s32 << shift))
    var total   = Simd.splatWide(0_s32)
    for row in height
    {
        let output = detail.values.buffer + row * 32
        if row < rows
        {
            let first  = luma + cast(u64, row << subsamplingY) * lumaStride
            let second = first + lumaStride
            var column = 0_u32
            while column < columns
            {
                if columns - column < 4 or not subsamplingX and columns - column < count
                {
                    // The rest of a block that ends within a vector.
                    let at    = column << subsamplingX
                    var value = cast(u32, first[at]) + (subsamplingX ? cast(u32, first[at + 1]) : 0_u32)
                    if subsamplingY
                    {
                        value += cast(u32, second[at]) + (subsamplingX ? cast(u32, second[at + 1]) : 0_u32)
                    }

                    output[column] = cast(s16, value << shift)
                    column         += 1
                    continue
                }

                if not subsamplingX
                {
                    var value = loadLanes!{T}(first + column, count)
                    if subsamplingY
                    {
                        value += loadLanes!{T}(second + column, count)
                    }

                    storeLanes!{s16}(output + column, value << shift, count)
                    column += count
                    continue
                }

                let part  = columns - column >= 8 ? 8_u32 : 4_u32
                var value = loadLanes!{T}(first + 2 * column, 2 * part)
                if subsamplingY
                {
                    value += loadLanes!{T}(second + 2 * column, 2 * part)
                }

                let words = Simd.packSigned(Simd.mulAddPairs(value, share))
                storeLanes!{s16}(output + column, Simd.join(words, words), part)
                column += part
            }

            for index in columns until width
            {
                output[index] = output[columns - 1]
            }
        }
        else
        {
            Memory.copy(output, output - 32, width * #sizeof(s16))
        }

        var column = 0_u32
        while column < width
        {
            let known = count == 4 ? Simd.join(Simd.lowHalf(loadLanes!{s16}(output, 4)) & FirstFour, Simd.splat(0_s16)) : loadLanes!{s16}(output + column, count)
            total  += Simd.mulAddPairs(known, ones)
            column += 16
        }
    }

    let area    = width * height
    let average = Simd.splatWide(cast(s16, (cast(u32, Simd.sum(total)) + area / 2) / area))
    for row in height
    {
        let line = detail.values.buffer + row * 32
        for half in (width + 15) / 16
        {
            Simd.store(line + half * 16, Simd.loadWide(line + half * 16) - average)
        }
    }
}

private const FirstFour: Simd.S16x8 = [-1, -1, -1, -1, 0, 0, 0, 0]

// Adds the luma detail, scaled by `alpha` eighths, to a chroma block that holds its `Dc` prediction.
func addChromaFromLuma!{T}(destination: [*] T, stride: u32, detail: *const LumaDetail, width, height: u32, alpha: s32, bitDepth: u32)
{
    // The product rounds away from zero, so the magnitudes go through and the sign comes back.
    let maximum = maximumSample!{T}(bitDepth)
    let scale   = Simd.splatWide(cast(s16, abs(alpha) << 9))
    let turned  = Simd.splatWide(alpha < 0 ? -1_s16 : 0_s16)
    let count   = min(width, 16_u32)
    for row in height
    {
        let line   = destination + cast(u64, row) * stride
        let values = detail.values.buffer + row * 32
        var column = 0_u32
        while column < width
        {
            let value  = Simd.loadWide(values + column)
            let sign   = (value >> 15) ^ turned
            let scaled = (Swag.vecMulRoundQ15(abs(value), scale) ^ sign) - sign
            storeLanes!{T}(line + column, limitLanes!{T}(loadLanes!{T}(line + column, count) + scaled, maximum), count)
            column += 16
        }
    }
}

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

// Samples before the corner of an edge and after its end, that wide loads may touch.
private const EdgeMargin = 16_u32

// The two edges of a block, whose entry `EdgeMargin` is the first sample beside the block and the one
// before it the corner. The storage holds words for deep samples and bytes otherwise.
struct IntraScratch
{
    above: [EdgeMargin + 128 + 48] u16
    left:  [EdgeMargin + 128 + 48] u16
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
        fillSamples!{T}(above + readable, before[readable - 1], count - readable)
    }
    else
    {
        fillSamples!{T}(above, block.haveLeft ? (origin - 1)[0] : cast(T, middle - 1), count)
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

        fillSamples!{T}(left + readable, left[readable - 1], count - readable)
    }
    else
    {
        fillSamples!{T}(left, block.haveAbove ? before[0] : cast(T, middle + 1), count)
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
        fillSamples!{T}(destination + cast(u64, row) * stride, cast(T, value), width)
    }
}

private func predictPaeth!{T}(destination: [*] T, stride: u32, above, left: [*] const T, width, height: u32)
{
    let corner = cast(s32, (above - 1)[0])
    for row in height
    {
        let line = destination + cast(u64, row) * stride
        let side = cast(s32, left[row])
        for column in width
        {
            let top        = cast(s32, above[column])
            let toSide     = abs(top - corner)
            let toTop      = abs(side - corner)
            let toCorner   = abs(top + side - 2 * corner)
            let fromSide   = toSide <= toTop and toSide <= toCorner
            let fromBeside = toTop <= toCorner ? top : corner
            line[column] = cast(T, fromSide ? side : fromBeside)
        }
    }
}

private func predictSmooth!{T}(destination: [*] T, stride: u32, above, left: [*] const T, width, height: u32, mode: IntraMode)
{
    let across = cast([*] const u8, SmoothWeights.buffer) + width - 4
    let down   = cast([*] const u8, SmoothWeights.buffer) + height - 4
    let right  = cast(s32, above[width - 1])
    let bottom = cast(s32, left[height - 1])
    for row in height
    {
        let line = destination + cast(u64, row) * stride
        for column in width
        {
            let vertical   = down[row] * (cast(s32, above[column]) - bottom) + 256 * bottom
            let horizontal = across[column] * (cast(s32, left[row]) - right) + 256 * right
            var value: s32
            switch mode
            {
            case .SmoothVertical:   value = (vertical + 128) >> 8
            case .SmoothHorizontal: value = (horizontal + 128) >> 8
            default: value = (vertical + horizontal + 256) >> 9
            }

            line[column] = cast(T, value)
        }
    }
}

// Predicts cells of four by two samples, each from the cells above and on its left.
private func predictRecursive!{T}(destination: [*] T, stride: u32, above, left: [*] const T, width, height, mode, bitDepth: u32)
{
    let maximum = maximumSample!{T}(bitDepth)
    let taps    = cast([*] const s8, RecursiveTaps.buffer) + mode * 56
    for cell in height / 2
    {
        let line   = destination + cast(u64, cell) * 2 * stride
        let before = cell ? line - stride : above
        for group in width / 4
        {
            let column = group * 4
            var known: [7] s32
            for index in 5_u32
            {
                // The corner of the first cell of a line lies on the left edge.
                known[index] = index or group or not cell ? (before + column + index - 1)[0] : left[cell * 2 - 1]
            }

            known[5] = group ? line[column - 1] : left[cell * 2]
            known[6] = group ? line[stride + column - 1] : left[cell * 2 + 1]
            for sample in 8_u32
            {
                var sum = 0_s32
                for index in 7_u32
                {
                    sum += taps[sample * 7 + index] * known[index]
                }

                let value = cast(s32, roundShiftSymmetric(sum, 4))
                line[(sample >> 2) * stride + column + (sample & 3)] = cast(T, clamp(value, 0, maximum))
            }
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

private func predictDirectional!{T}(destination: [*] T, stride: u32, above, left: [*] T, block: *const IntraBlock)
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
            fillSamples!{T}(destination + cast(u64, row) * stride, left[row], width)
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

    #[Swag.Inline]
    func between(edge: [*] const T, base, position: s32)->T
    {
        let weight = cast(u32, (position >> 1) & 31)
        let first  = cast(u32, (edge + base)[0])
        let second = cast(u32, (edge + base + 1)[0])
        return cast(T, (first * (32 - weight) + second * weight + 16) >> 5)
    }

    if angle < 90
    {
        let slope = cast(s32, DirectionSlopes[angle])
        let last  = cast(s32, (sides - 1) << upsampleAbove)
        for row in height
        {
            let line     = destination + cast(u64, row) * stride
            let position = cast(s32, row + 1) * slope
            for column in width
            {
                let base = (position >> cast(u8, 6 - upsampleAbove)) + cast(s32, column << upsampleAbove)
                line[column] = base < last ? between(above, base, position << cast(u8, upsampleAbove)) : above[last]
            }
        }
    }
    else if angle < 180
    {
        let slopeX = cast(s32, DirectionSlopes[180 - angle])
        let slopeY = cast(s32, DirectionSlopes[angle - 90])
        for row in height
        {
            let line = destination + cast(u64, row) * stride
            for column in width
            {
                let position = cast(s32, column << 6) - cast(s32, row + 1) * slopeX
                let base     = position >> cast(u8, 6 - upsampleAbove)
                if base >= -(1_s32 << upsampleAbove)
                {
                    line[column] = between(above, base, position << cast(u8, upsampleAbove))
                    continue
                }

                let side = cast(s32, row << 6) - cast(s32, column + 1) * slopeY
                line[column] = between(left, side >> cast(u8, 6 - upsampleLeft), side << cast(u8, upsampleLeft))
            }
        }
    }
    else
    {
        // Past the end of the edge its last sample goes on, like the filler that follows it.
        let slope = cast(s32, DirectionSlopes[270 - angle])
        let last  = cast(s32, (sides - 1) << upsampleLeft)
        for column in width
        {
            let position = cast(s32, column + 1) * slope
            for row in height
            {
                let base = (position >> cast(u8, 6 - upsampleLeft)) + cast(s32, row << upsampleLeft)
                destination[cast(u64, row) * stride + column] = base < last ? between(left, base, position << cast(u8, upsampleLeft)) : left[last]
            }
        }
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
    default:     predictDirectional!{T}(destination, stride, above, left, block)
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
// samples decoded from there, at least one chroma sample each way; the last ones repeat beyond.
func gatherLumaDetail!{T}(detail: *LumaDetail, luma: [*] const T, lumaStride, knownWidth, knownHeight, width, height, subsamplingX, subsamplingY: u32)
{
    let lastColumn = max(knownWidth, 1_u32 << subsamplingX) - (1_u32 << subsamplingX)
    let lastRow    = max(knownHeight, 1_u32 << subsamplingY) - (1_u32 << subsamplingY)
    let shift      = 3 - subsamplingX - subsamplingY
    var sum        = 0_u32
    for row in height
    {
        let first  = luma + cast(u64, min(row << subsamplingY, lastRow)) * lumaStride
        let second = first + (subsamplingY ? lumaStride : 0_u32)
        for column in width
        {
            let at    = min(column << subsamplingX, lastColumn)
            var value = cast(u32, first[at])
            if subsamplingX
            {
                value += first[at + 1]
            }

            if subsamplingY
            {
                value += second[at]
                if subsamplingX
                {
                    value += second[at + 1]
                }
            }

            value <<= cast(u8, shift)
            sum   += value
            detail.values.buffer[row * 32 + column] = cast(s16, value)
        }
    }

    let count   = width * height
    let average = cast(s16, (sum + count / 2) / count)
    for row in height
    {
        for column in width
        {
            detail.values.buffer[row * 32 + column] -= average
        }
    }
}

// Adds the luma detail, scaled by `alpha` eighths, to a chroma block that holds its `Dc` prediction.
func addChromaFromLuma!{T}(destination: [*] T, stride: u32, detail: *const LumaDetail, width, height: u32, alpha: s32, bitDepth: u32)
{
    let maximum = maximumSample!{T}(bitDepth)
    for row in height
    {
        let line = destination + cast(u64, row) * stride
        for column in width
        {
            let scaled = cast(s32, roundShiftSymmetric(alpha * cast(s32, detail.values.buffer[row * 32 + column]), 6))
            line[column] = cast(T, clamp(cast(s32, line[column]) + scaled, 0, maximum))
        }
    }
}

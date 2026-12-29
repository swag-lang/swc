//! Format: JPEG 2000 inverse discrete wavelet transform (ITU-T T.800 Annex F).
//! Role: Reconstructs tile-component samples from recursively packed LL, HL, LH and HH bands.
//
#global namespace Jp2

using Swag, Core, Core.Errors

private const WaveletScale    = 1.230174104914001_f32
private const WaveletInvScale = 1.0_f32 / WaveletScale
private const DwtAlpha        = -1.586134342059924_f32
private const DwtBeta         = -0.052980118572961_f32
private const DwtGamma        = 0.882911075530934_f32
private const DwtDelta        = 0.443506852043971_f32

private const MaxDecompositions = 32
private const ColumnBlockWidth  = 16_u64

// JPEG 2000 alternates sample parity on the absolute component grid. These counts
// therefore differ by one when an odd-length line starts at an odd coordinate.
#[Swag.Inline]
private func lowCount(length, phase: u64)->u64 => (length + 1 - phase) / 2

#[Swag.Inline]
private func mirrorEndpoints!{T}(line: [*] T, length: u64)
{
    // One reflected sample suffices for each lifting stage, since it updates only one parity.
    (line - 1)[0] = line[1]
    line[length]  = line[length - 2]
}

private func lift53(line: [*] s64, length, phase: u64)
{
    if length == 1
    {
        if phase
        {
            line[0] /= 2
        }

        return
    }

    let low = lowCount(length, phase)
    mirrorEndpoints(line, length)
    for i in low
    {
        let at = line + 2 * i + phase
        at[0] -= ((at - 1)[0] + at[1] + 2) >> 2
    }

    mirrorEndpoints(line, length)
    for i in length - low
    {
        let at = line + 2 * i + (1 - phase)
        at[0] += ((at - 1)[0] + at[1]) >> 1
    }
}

#[Swag.Inline]
private func liftFloat!{T}(line: [*] T, length, phase: u64, coefficient: f32)
{
    mirrorEndpoints(line, length)
    for i in lowCount(length, phase)
    {
        let at = line + 2 * i + phase
        at[0] += coefficient * ((at - 1)[0] + at[1])
    }
}

private func lift97!{T}(line: [*] T, length, phase: u64)
{
    if length == 1
    {
        if phase
        {
            line[0] *= 0.5_f32
        }

        return
    }

    let low = lowCount(length, phase)
    for i in low
    {
        line[2 * i + phase] *= WaveletScale
    }

    for i in length - low
    {
        line[2 * i + (1 - phase)] *= WaveletInvScale
    }

    liftFloat(line, length, phase, -DwtDelta)
    liftFloat(line, length, 1 - phase, -DwtGamma)
    liftFloat(line, length, phase, -DwtBeta)
    liftFloat(line, length, 1 - phase, -DwtAlpha)
}

// Forward lifting follows T.800 Annex F in the opposite order to synthesis.
private func analyze97(source: [*] f32, count, step: u64, line: [*] f32)
{
    if count < 2
    {
        return
    }

    for i in count
    {
        line[i] = source[i * step]
    }

    liftFloat(line, count, 1, DwtAlpha)
    liftFloat(line, count, 0, DwtBeta)
    liftFloat(line, count, 1, DwtGamma)
    liftFloat(line, count, 0, DwtDelta)

    let low = lowCount(count, 0)
    for i in low
    {
        source[i * step] = line[2 * i] * WaveletInvScale
    }

    for i in count - low
    {
        source[(low + i) * step] = line[2 * i + 1] * WaveletScale
    }
}

private func liftFourAnalysisColumns(line: [*] Math.Simd.F32x4, count, phase: u64, coefficient: f32)
{
    mirrorEndpoints(line, count)
    let factor = Math.Simd.splat(coefficient)
    for i in lowCount(count, phase)
    {
        let at = line + 2 * i + phase
        at[0] += factor * ((at - 1)[0] + at[1])
    }
}

private func analyze97ColumnGroup(source: [*] f32, count, step: u64, line: [*] Math.Simd.F32x4)
{
    if count < 2
    {
        return
    }

    using Math.Simd
    for i in count
    {
        line[i] = load(source + i * step)
    }

    liftFourAnalysisColumns(line, count, 1, DwtAlpha)
    liftFourAnalysisColumns(line, count, 0, DwtBeta)
    liftFourAnalysisColumns(line, count, 1, DwtGamma)
    liftFourAnalysisColumns(line, count, 0, DwtDelta)
    let low       = lowCount(count, 0)
    let evenScale = splat(WaveletInvScale)
    let oddScale  = splat(WaveletScale)
    for i in low
    {
        store(source + i * step, line[2 * i] * evenScale)
    }

    for i in count - low
    {
        store(source + (low + i) * step, line[2 * i + 1] * oddScale)
    }
}

private func analyze97Row(row: [*] f32, width: u64, scratch: [*] f32)
{
    using Math.Simd
    let low    = lowCount(width, 0)
    let high   = width - low
    let even   = scratch + 1
    let odd    = even + low + 2
    let groups = high / 4
    let words  = cast([*] const u32, row)
    for group in groups
    {
        let start = 4 * group
        let first = load(words + start * 2)
        let last  = load(words + start * 2 + 4)
        store(even + start, cast #bit(F32x4, deinterleaveEven(first, last)))
        store(odd + start, cast #bit(F32x4, deinterleaveOdd(first, last)))
    }

    for i in groups * 4 until high
    {
        even[i] = row[i * 2]
        odd[i]  = row[i * 2 + 1]
    }

    if width & 1
    {
        even[high] = row[2 * high]
    }

    liftFloatBand(odd, even, high, low, 1, DwtAlpha)
    liftFloatBand(even, odd, low, high, 0, DwtBeta)
    liftFloatBand(odd, even, high, low, 1, DwtGamma)
    liftFloatBand(even, odd, low, high, 0, DwtDelta)
    copyFloatBand(row, even, low, WaveletInvScale)
    copyFloatBand(row + low, odd, high, WaveletScale)
}

// A power-of-two tile size keeps the encoder's analysis origin even at each level.
internal func forward97(samples: [..] f32, width, height, levels: u32)
{
    if not levels
    {
        return
    }

    var picture = samples
    let matrix  = picture.buffer
    let stride  = cast(u64, width)
    var scratch: Array!{f32}
    scratch.reserve(cast(u64, Math.max(width, height)) + 4)
    var columns: Array!{Math.Simd.F32x4}
    columns.reserve(cast(u64, height) + 2)
    let line   = scratch.storage() + 1
    let column = columns.storage() + 1
    var w      = cast(u64, width)
    var h      = cast(u64, height)
    for _ in levels
    {
        let groups = w / 4
        for x in groups
        {
            analyze97ColumnGroup(matrix + x * 4, h, stride, column)
        }

        for x in groups * 4 until w
        {
            analyze97(matrix + x, h, stride, line)
        }

        if w >= 16
        {
            for y in h
            {
                analyze97Row(matrix + y * stride, w, scratch.storage())
            }
        }
        else
        {
            for y in h
            {
                analyze97(matrix + y * stride, w, 1, line)
            }
        }

        w = (w + 1) / 2
        h = (h + 1) / 2
    }
}

#[Swag.Inline]
private func lift!{T}(line: [*] T, length, phase: u64)
{
    #static if T == s64
    {
        lift53(line, length, phase)
    }
    else
    {
        lift97(line, length, phase)
    }
}

#[Swag.Inline]
private func narrow!{T, Scratch}(value: Scratch)->T fail
{
    #static if T == s32
    {
        if value < Swag.S32.Min or value > Swag.S32.Max
        {
            fail InvalidFormatError{"JPEG 2000 inverse wavelet coefficient exceeds its signed range"}
        }
    }

    return cast(T, value)
}

#[Swag.Inline]
private func averageFloor(a, b: Math.Simd.S32x4)->Math.Simd.S32x4 => (a & b) + ((a ^ b) >> 1)

#[Swag.Inline]
private func lift53Vector!{Update: bool, Fast: bool}(before, left, right: Math.Simd.S32x4, overflow: *Math.Simd.S32x4)->Math.Simd.S32x4
{
    #static if Fast
    {
        let sum = left + right
        return Update ? before - ((sum + 2) >> 2) : before + (sum >> 1)
    }

    // These identities avoid an overflow in the sum of two signed samples.
    let middle = averageFloor(left, right)
    #static if Update
    {
        let correction = (middle >> 1) + (middle & 1)
        let after      = before - correction
        deref overflow |= (before ^ correction) & (before ^ after)
        return after
    }
    else
    {
        let after = before + middle
        deref overflow |= (before ^ after) & (middle ^ after)
        return after
    }
}

private func copyFloatBand(target: [*] f32, from: [*] const f32, count: u64, coefficient: f32)
{
    let scale  = Math.Simd.splat(coefficient)
    let groups = count / 4
    for i in groups
    {
        Math.Simd.store(target + i * 4, scale * Math.Simd.load(from + i * 4))
    }

    for i in groups * 4 until count
    {
        target[i] = from[i] * coefficient
    }
}

private func liftFloatBand(target, other: [*] f32, targetCount, count, phase: u64, coefficient: f32)
{
    (other - 1)[0] = other[0]
    other[count]   = other[count - 1]
    let neighbor = other + phase - 1
    let groups   = targetCount / 4
    let factor   = Math.Simd.splat(coefficient)
    for group in groups
    {
        let i = group * 4
        let a = Math.Simd.load(neighbor + i)
        let b = Math.Simd.load(neighbor + i + 1)
        Math.Simd.store(target + i, Math.Simd.load(target + i) + factor * (a + b))
    }

    for i in groups * 4 until targetCount
    {
        target[i] += coefficient * (neighbor[i] + neighbor[i + 1])
    }
}

private func interleaveFloatRow(row, first, second: [*] f32, width: u64)
{
    let pairs       = width / 2
    let groups      = pairs / 4
    let destination = cast([*] u32, row)
    for group in groups
    {
        let i     = group * 4
        let left  = Math.Simd.load(cast([*] const u32, first + i))
        let right = Math.Simd.load(cast([*] const u32, second + i))
        Math.Simd.store(destination + i * 2, Math.Simd.interleaveLow(left, right))
        Math.Simd.store(destination + i * 2 + 4, Math.Simd.interleaveHigh(left, right))
    }

    for i in groups * 4 until pairs
    {
        row[i * 2]     = first[i]
        row[i * 2 + 1] = second[i]
    }

    if width & 1
    {
        row[width - 1] = first[pairs]
    }
}

private func reconstructFloatRows(matrix: [*] f32, stride, width, height, phase: u64, scratch: [*] f32)
{
    let low      = lowCount(width, phase)
    let high     = width - low
    let lowBand  = scratch + 1
    let highBand = lowBand + low + 2
    for y in height
    {
        let row = matrix + y * stride
        copyFloatBand(lowBand, row, low, WaveletScale)
        copyFloatBand(highBand, row + low, high, WaveletInvScale)
        liftFloatBand(lowBand, highBand, low, high, phase, -DwtDelta)
        liftFloatBand(highBand, lowBand, high, low, 1 - phase, -DwtGamma)
        liftFloatBand(lowBand, highBand, low, high, phase, -DwtBeta)
        liftFloatBand(highBand, lowBand, high, low, 1 - phase, -DwtAlpha)

        let first  = phase ? highBand : lowBand
        let second = phase ? lowBand : highBand
        interleaveFloatRow(row, first, second, width)
    }
}

#[Swag.Inline]
private func scalarLow53(rawLow, rawHigh: [*] const s32, i, highCount, phase: u64)->s32 fail
{
    let next  = i + phase
    let left  = next ? Math.min(next - 1, highCount - 1) : 0_u64
    let right = Math.min(next, highCount - 1)
    let sum   = cast(s64, rawHigh[left]) + rawHigh[right]
    return try narrow!{s32, s64}(cast(s64, rawLow[i]) - ((sum + 2) >> 2))
}

private func reconstructIntegerRows!{Fast: bool}(matrix: [*] s32, stride, width, height, phase: u64, lowBand: [*] s32) fail
{
    let low        = lowCount(width, phase)
    let high       = width - low
    let first      = 1 - phase
    let groups     = Math.min(low - first, high - 1) / 4
    let pairs      = width / 2
    let pairGroups = pairs / 4
    for y in height
    {
        let row      = matrix + y * stride
        let rawHigh  = row + low
        var overflow = Math.Simd.splat(0_s32)
        if first
        {
            lowBand[0] = try scalarLow53(row, rawHigh, 0, high, phase)
        }

        for group in groups
        {
            let index    = group * 4 + first
            let delta    = rawHigh + group * 4
            let lowValue = Math.Simd.load(row + index)
            let left     = Math.Simd.load(delta)
            let right    = Math.Simd.load(delta + 1)
            Math.Simd.store(lowBand + index, lift53Vector!{true, Fast}(lowValue, left, right, ref overflow))
        }

        for index in first + groups * 4 until low
        {
            lowBand[index] = try scalarLow53(row, rawHigh, index, high, phase)
        }

        (lowBand - 1)[0] = lowBand[0]
        lowBand[low]     = lowBand[low - 1]
        let neighbor    = lowBand - phase
        let destination = cast([*] u32, row)

        // Forward interleaving consumes each original high-pass value before overwriting it.
        for group in pairGroups
        {
            let index      = group * 4
            let evenValues = Math.Simd.load(lowBand + index)
            let oddValues  = lift53Vector!{false, Fast}(Math.Simd.load(rawHigh + index),
                                                        Math.Simd.load(neighbor + index), Math.Simd.load(neighbor + index + 1), ref overflow)
            let left  = cast #bit(Math.Simd.U32x4, phase ? oddValues : evenValues)
            let right = cast #bit(Math.Simd.U32x4, phase ? evenValues : oddValues)
            Math.Simd.store(destination + index * 2, Math.Simd.interleaveLow(left, right))
            Math.Simd.store(destination + index * 2 + 4, Math.Simd.interleaveHigh(left, right))
        }

        for index in pairGroups * 4 until pairs
        {
            let sum = cast(s64, neighbor[index]) + neighbor[index + 1]
            let odd = try narrow!{s32, s64}(cast(s64, rawHigh[index]) + (sum >> 1))
            row[index * 2 + phase]     = lowBand[index]
            row[index * 2 + 1 - phase] = odd
        }

        if width & 1
        {
            if phase
            {
                row[width - 1] = try narrow!{s32, s64}(cast(s64, rawHigh[pairs]) + lowBand[pairs - 1])
            }
            else
            {
                row[width - 1] = lowBand[pairs]
            }
        }

        #static if not Fast
        {
            if Math.Simd.bitmask(overflow < Math.Simd.splat(0_s32))
            {
                fail InvalidFormatError{"JPEG 2000 inverse wavelet coefficient exceeds its signed range"}
            }
        }
    }
}

private func reconstructRows!{T, Scratch, Fast: bool}(matrix: [*] T, stride, width, height, phase: u64, line: [*] Scratch) fail
{
    // Wide coefficients use only the scalar lifting below.
    if width >= 16 and T != s64
    {
        #static if T == s32
        {
            try reconstructIntegerRows!{Fast}(matrix, stride, width, height, phase, cast([*] s32, line - 1) + 1)
        }
        else
        {
            #static if T == f32
            {
                reconstructFloatRows(matrix, stride, width, height, phase, line - 1)
            }
        }

        return
    }

    if width == 1
    {
        if phase
        {
            for y in height
            {
                matrix[y * stride] /= 2
            }
        }

        return
    }

    let low = lowCount(width, phase)
    for y in height
    {
        let row = matrix + y * stride
        for i in low
        {
            line[2 * i + phase] = cast(Scratch, row[i])
        }

        for i in width - low
        {
            line[2 * i + (1 - phase)] = cast(Scratch, row[i + low])
        }

        lift(line, width, phase)
        #static if T == Scratch
        {
            Memory.copy(row, line, width * #sizeof(T))
        }
        else
        {
            for i in width
            {
                row[i] = try narrow!{T, Scratch}(line[i])
            }
        }
    }
}

private func reconstructIntegerColumns!{Fast: bool}(matrix: [*] s32, stride, blocks, height, phase: u64, scratch: [*] Math.Simd.S32x4) fail
{
    const VectorsPerBlock = ColumnBlockWidth / 4
    let low      = lowCount(height, phase)
    let lastHigh = height - low - 1
    let endsHigh = ((height - 1) & 1) != phase
    var block: u64
    while block < blocks
    {
        let count     = Math.min(VectorsPerBlock, blocks - block)
        let inputLow  = matrix + block * 4
        let inputHigh = inputLow + low * stride
        var previousLow:  [VectorsPerBlock] Math.Simd.S32x4
        var previousHigh: [VectorsPerBlock] Math.Simd.S32x4
        var overflow  = Math.Simd.splat(0_s32)
        for lane in count
        {
            let start   = lane * 4
            let delta   = Math.Simd.load(inputHigh + start)
            let right   = Math.Simd.load(inputHigh + Math.min(phase, lastHigh) * stride + start)
            let initial = lift53Vector!{true, Fast}(Math.Simd.load(inputLow + start), delta, right, ref overflow)
            scratch[phase * count + lane] = initial
            if phase
            {
                scratch[lane] = lift53Vector!{false, Fast}(delta, initial, initial, ref overflow)
            }

            previousLow[lane]  = initial
            previousHigh[lane] = right
        }

        for row in 1 until low
        {
            let source     = inputLow + row * stride
            let high       = inputHigh + Math.min(row + phase, lastHigh) * stride
            let lowOutput  = scratch + (2 * row + phase) * count
            let highOutput = lowOutput - count
            for lane in count
            {
                let delta = previousHigh[lane]
                let right = Math.Simd.load(high + lane * 4)
                let next  = lift53Vector!{true, Fast}(Math.Simd.load(source + lane * 4), delta, right, ref overflow)
                highOutput[lane]   = lift53Vector!{false, Fast}(delta, previousLow[lane], next, ref overflow)
                lowOutput[lane]    = next
                previousLow[lane]  = next
                previousHigh[lane] = right
            }
        }

        if endsHigh
        {
            let target = scratch + (height - 1) * count
            for lane in count
            {
                let previous = previousLow[lane]
                target[lane] = lift53Vector!{false, Fast}(previousHigh[lane], previous, previous, ref overflow)
            }
        }

        #static if not Fast
        {
            if Math.Simd.bitmask(overflow < Math.Simd.splat(0_s32))
            {
                fail InvalidFormatError{"JPEG 2000 inverse wavelet coefficient exceeds its signed range"}
            }
        }

        for row in height
        {
            let target = inputLow + row * stride
            let source = scratch + row * count
            for lane in count
            {
                Math.Simd.store(target + lane * 4, source[lane])
            }
        }

        block += count
    }
}

private func reconstructFloatColumns(matrix: [*] f32, stride, blocks, height, phase, pitch: u64, line: [*] Math.Simd.F32x4)
{
    const VectorsPerBlock = ColumnBlockWidth / 4
    let low  = lowCount(height, phase)
    let high = height - low
    var block: u64
    while block < blocks
    {
        let count  = Math.min(VectorsPerBlock, blocks - block)
        let column = matrix + block * 4
        for row in low
        {
            let source = column + row * stride
            let target = line + 2 * row + phase
            for lane in count
            {
                target[lane * pitch] = Math.Simd.load(source + lane * 4)
            }
        }

        for row in high
        {
            let source = column + (row + low) * stride
            let target = line + 2 * row + (1 - phase)
            for lane in count
            {
                target[lane * pitch] = Math.Simd.load(source + lane * 4)
            }
        }

        for lane in count
        {
            let buffer = line + lane * pitch
            lift97(buffer, height, phase)
        }

        for row in height
        {
            let target = column + row * stride
            let source = line + row
            for lane in count
            {
                Math.Simd.store(target + lane * 4, source[lane * pitch])
            }
        }

        block += count
    }
}

private func reconstructColumns!{T, Scratch, Fast: bool}(matrix: [*] T, stride, width, height, phase: u64, scratch: [*] Scratch, pitch: u64) fail
{
    if height == 1
    {
        if phase
        {
            for x in width
            {
                matrix[x] /= 2
            }
        }

        return
    }

    let blocks = T == s64 ? 0_u64 : width / 4
    if blocks
    {
        let storage = scratch - 1
        #static if T == s32
        {
            try reconstructIntegerColumns!{Fast}(matrix, stride, blocks, height, phase, cast([*] Math.Simd.S32x4, storage))
        }
        else
        {
            #static if T == f32
            {
                reconstructFloatColumns(matrix, stride, blocks, height, phase, pitch, cast([*] Math.Simd.F32x4, storage) + 1)
            }
        }
    }

    let low = lowCount(height, phase)
    var x   = blocks * 4
    while x < width
    {
        let count = Math.min(ColumnBlockWidth, width - x)
        for row in low
        {
            let input = matrix + row * stride + x
            let line  = scratch + 2 * row + phase
            for lane in count
            {
                line[lane * pitch] = cast(Scratch, input[lane])
            }
        }

        for row in height - low
        {
            let input = matrix + (row + low) * stride + x
            let line  = scratch + 2 * row + (1 - phase)
            for lane in count
            {
                line[lane * pitch] = cast(Scratch, input[lane])
            }
        }

        for lane in count
        {
            lift(scratch + lane * pitch, height, phase)
        }

        for row in height
        {
            let output = matrix + row * stride + x
            let line   = scratch + row
            for lane in count
            {
                output[lane] = try narrow!{T, Scratch}(line[lane * pitch])
            }
        }

        x += count
    }
}

// Large levels are split between workers. Rows are independent of each other, and so are columns.
private struct SynthesisLevel!{T, Scratch}
{
    matrix:  [*] T
    scratch: [*] Scratch     // `total` values for each lane.
    stride, pitch, total, width, height, x, y: u64
}

private func synthesizeRows!{T, Scratch, Fast: bool}(work: *SynthesisLevel!{T, Scratch}, lane, lanes: u32) fail
{
    let start = work.height * lane / lanes
    let end   = work.height * (lane + 1) / lanes
    try reconstructRows!{T, Scratch, Fast}(work.matrix + start * work.stride, work.stride, work.width, end - start,
                                           work.x & 1, work.scratch + lane * work.total + 1)
}

private func synthesizeColumns!{T, Scratch, Fast: bool}(work: *SynthesisLevel!{T, Scratch}, lane, lanes: u32) fail
{
    // Whole column blocks keep every column on the same code path for any lane count.
    let blocks = (work.width + ColumnBlockWidth - 1) / ColumnBlockWidth
    let start  = blocks * lane / lanes * ColumnBlockWidth
    let end    = Math.min(blocks * (lane + 1) / lanes * ColumnBlockWidth, work.width)
    if start < end
    {
        try reconstructColumns!{T, Scratch, Fast}(work.matrix + start, work.stride, end - start, work.height,
                                                  work.y & 1, work.scratch + lane * work.total + 1, work.pitch)
    }
}

private func synthesize!{T, Scratch, Fast: bool}(coefficients: [..] T, width, height, x0, y0, levels: u32, useWorkers: bool) fail
{
    let stride = cast(u64, width)
    if stride * height != coefficients.count or levels > MaxDecompositions
    {
        fail InvalidFormatError{"JPEG 2000 wavelet geometry does not match the coefficient plane"}
    }

    if not width or not height or not levels
    {
        return
    }

    let xLimit = cast(u64, x0) + width
    let yLimit = cast(u64, y0) + height

    // Horizontal lines reuse the first lane. Columns use the same scratch in cache-sized blocks.
    let most  = useWorkers ? laneCount(coefficients.count) : 1_u32
    let pitch = Math.max(stride, cast(u64, height)) + 2
    let total = pitch * Math.min(ColumnBlockWidth, stride)
    var scratch: Array!{Scratch}
    scratch.grow(total * most)
    scratch.count = total * most
    var work = SynthesisLevel!{T, Scratch}{matrix: coefficients.buffer, scratch: scratch.storage(), stride: stride, pitch: pitch, total: total}
    for level in levels
    {
        let shift = levels - level - 1
        let bias  = (1_u64 << shift) - 1
        work.x      = (cast(u64, x0) + bias) >> shift
        work.y      = (cast(u64, y0) + bias) >> shift
        work.width  = ((xLimit + bias) >> shift) - work.x
        work.height = ((yLimit + bias) >> shift) - work.y
        if not work.width or not work.height
        {
            continue
        }

        let lanes = most > 1 ? laneCount(work.width * work.height) : 1_u32
        try runLanes(ref work, lanes, func(input, lane, lanes) fail => try synthesizeRows!{T, Scratch, Fast}(input, lane, lanes))
        try runLanes(ref work, lanes, func(input, lane, lanes) fail => try synthesizeColumns!{T, Scratch, Fast}(input, lane, lanes))
    }
}

// Coefficients are signed integer quadrants with full tile stride. On success the plane
// contains top-down spatial samples, before the component's level shift or color transform.
private func simpleAddsFit53(coefficients: [..] const s32, levels: u32)->bool
{
    if not levels or levels > MaxDecompositions
    {
        return false
    }

    // From input magnitudes <= M, a lifting pass produces magnitudes <= (5*M+1)/2.
    // Reserve room for two neighboring samples and the rounding constant at every resolution.
    var limit = Swag.S32.Max / 2 - 1
    for _ in 2 * levels
    {
        limit = (2 * limit - 1) / 5
        if limit < 256
        {
            return false
        }
    }

    var minimum = Math.Simd.splat(0_s32)
    var maximum = minimum
    let groups  = coefficients.count / 4
    for group in groups
    {
        let values = Math.Simd.load(coefficients.buffer + group * 4)
        minimum = Math.min(minimum, values)
        maximum = Math.max(maximum, values)
    }

    if Math.Simd.minimum(minimum) < -limit or Math.Simd.maximum(maximum) > limit
    {
        return false
    }

    for i in groups * 4 until coefficients.count
    {
        let value = coefficients[i]
        if value < -limit or value > limit
        {
            return false
        }
    }

    return true
}

internal func inverse53(coefficients: [..] s32, width, height, x0, y0, levels: u32, useWorkers = false) fail
{
    if simpleAddsFit53(coefficients, levels)
    {
        try synthesize!{s32, s64, true}(coefficients, width, height, x0, y0, levels, useWorkers)
    }
    else
    {
        try synthesize!{s32, s64, false}(coefficients, width, height, x0, y0, levels, useWorkers)
    }
}

// Coefficients of samples above 16 bits can exceed 32 bits between the lifting steps.
internal func inverse53Wide(coefficients: [..] s64, width, height, x0, y0, levels: u32, useWorkers = false) fail
{
    try synthesize!{s64, s64, false}(coefficients, width, height, x0, y0, levels, useWorkers)
}

// Input coefficients are dequantized with the nominal subband gains 0/1/1/2.
// Lifting uses the standard K and reciprocal K normalization.
internal func inverse97(coefficients: [..] f32, width, height, x0, y0, levels: u32, useWorkers = false) fail
{
    try synthesize!{f32, f32, false}(coefficients, width, height, x0, y0, levels, useWorkers)
}

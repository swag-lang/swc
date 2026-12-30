//! Format: JPEG 2000 inverse discrete wavelet transform (ITU-T T.800 Annex F).
//! Role: Reconstructs tile-component samples from recursively packed LL, HL, LH and HH bands.
//
#global #[Swag.StrictSafety]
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

// A line has one mirrored slot on each side: sample `i` is `line[i + 1]`.
#[Swag.Inline]
private func mirrorEndpoints!{T}(line: [..] T, length: u64)
{
    // One reflected sample suffices for each lifting stage, since it updates only one parity.
    line[0] = line[2]
    line[length + 1] = line[length - 1]
}

private func lift53(line: [..] s64, length, phase: u64)
{
    if length == 1
    {
        if phase
        {
            line[1] /= 2
        }

        return
    }

    let low = lowCount(length, phase)
    mirrorEndpoints(line, length)
    for i in low
    {
        let at = 2 * i + phase + 1
        line[at] -= (line[at - 1] + line[at + 1] + 2) >> 2
    }

    mirrorEndpoints(line, length)
    for i in length - low
    {
        let at = 2 * i + (1 - phase) + 1
        line[at] += (line[at - 1] + line[at + 1]) >> 1
    }
}

#[Swag.Inline]
private func liftFloat!{T}(line: [..] T, length, phase: u64, coefficient: f32)
{
    mirrorEndpoints(line, length)
    for i in lowCount(length, phase)
    {
        let at = 2 * i + phase + 1
        line[at] += coefficient * (line[at - 1] + line[at + 1])
    }
}

private func lift97!{T}(line: [..] T, length, phase: u64)
{
    if length == 1
    {
        if phase
        {
            line[1] *= 0.5_f32
        }

        return
    }

    let low = lowCount(length, phase)
    for i in low
    {
        line[2 * i + phase + 1] *= WaveletScale
    }

    for i in length - low
    {
        line[2 * i + (1 - phase) + 1] *= WaveletInvScale
    }

    liftFloat(line, length, phase, -DwtDelta)
    liftFloat(line, length, 1 - phase, -DwtGamma)
    liftFloat(line, length, phase, -DwtBeta)
    liftFloat(line, length, 1 - phase, -DwtAlpha)
}

// Forward lifting follows T.800 Annex F in the opposite order to synthesis.
private func analyze97(source: [..] s32, count, step: u64, line: [..] f32)
{
    if count < 2
    {
        return
    }

    for i in count
    {
        line[i + 1] = cast #bit(f32, source[i * step])
    }

    liftFloat(line, count, 1, DwtAlpha)
    liftFloat(line, count, 0, DwtBeta)
    liftFloat(line, count, 1, DwtGamma)
    liftFloat(line, count, 0, DwtDelta)

    let low = lowCount(count, 0)
    for i in low
    {
        source[i * step] = cast #bit(s32, line[2 * i + 1] * WaveletInvScale)
    }

    for i in count - low
    {
        source[(low + i) * step] = cast #bit(s32, line[2 * i + 2] * WaveletScale)
    }
}

private func liftFourAnalysisColumns(line: [..] Math.Simd.F32x4, count, phase: u64, coefficient: f32)
{
    mirrorEndpoints(line, count)
    let factor = Math.Simd.splat(coefficient)
    for i in lowCount(count, phase)
    {
        let at = 2 * i + phase + 1
        line[at] += factor * (line[at - 1] + line[at + 1])
    }
}

private func analyze97ColumnGroup(source: [..] s32, count, step: u64, line: [..] Math.Simd.F32x4)
{
    if count < 2
    {
        return
    }

    using Math.Simd
    for i in count
    {
        line[i + 1] = Slice.loadAt!{F32x4}(source, i * step)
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
        Slice.storeAt(source, i * step, line[2 * i + 1] * evenScale)
    }

    for i in count - low
    {
        Slice.storeAt(source, (low + i) * step, line[2 * i + 2] * oddScale)
    }
}

private func analyze97Row(row: [..] s32, width: u64, scratch: [..] f32)
{
    using Math.Simd
    let low    = lowCount(width, 0)
    let high   = width - low
    let even   = scratch[until low + 2]
    let odd    = scratch[low + 2 until low + high + 4]
    let groups = high / 4
    for group in groups
    {
        let start = 4 * group
        let first = Slice.loadAt!{U32x4}(row, start * 2)
        let last  = Slice.loadAt!{U32x4}(row, start * 2 + 4)
        Slice.storeAt(even, start + 1, cast #bit(F32x4, deinterleaveEven(first, last)))
        Slice.storeAt(odd, start + 1, cast #bit(F32x4, deinterleaveOdd(first, last)))
    }

    for i in groups * 4 until high
    {
        even[i + 1] = cast #bit(f32, row[i * 2])
        odd[i + 1]  = cast #bit(f32, row[i * 2 + 1])
    }

    if width & 1
    {
        even[high + 1] = cast #bit(f32, row[2 * high])
    }

    liftFloatBand(odd, even, high, low, 1, DwtAlpha)
    liftFloatBand(even, odd, low, high, 0, DwtBeta)
    liftFloatBand(odd, even, high, low, 1, DwtGamma)
    liftFloatBand(even, odd, low, high, 0, DwtDelta)
    copyFloatBand(row[until low], even[1 until low + 1], WaveletInvScale)
    copyFloatBand(row[low until width], odd[1 until high + 1], WaveletScale)
}

// The encoder stores float coefficient bits in its integer planes until quantization.
// A power-of-two tile size keeps the analysis origin even at each level.
internal func forward97(samples: [..] s32, width, height, levels: u32)
{
    if not levels
    {
        return
    }

    let stride = cast(u64, width)
    var scratch: Array!{f32}
    scratch.resize(cast(u64, Math.max(width, height)) + 4)
    var columns: Array!{Math.Simd.F32x4}
    columns.resize(cast(u64, height) + 2)
    let line   = scratch.toSlice()
    let column = columns.toSlice()
    var w      = cast(u64, width)
    var h      = cast(u64, height)
    for _ in levels
    {
        let groups = w / 4
        for x in groups
        {
            analyze97ColumnGroup(samples[x * 4 until samples.count], h, stride, column)
        }

        for x in groups * 4 until w
        {
            analyze97(samples[x until samples.count], h, stride, line)
        }

        if w >= 16
        {
            for y in h
            {
                analyze97Row(samples[y * stride until y * stride + w], w, line)
            }
        }
        else
        {
            for y in h
            {
                analyze97(samples[y * stride until y * stride + w], w, 1, line)
            }
        }

        w = (w + 1) / 2
        h = (h + 1) / 2
    }
}

#[Swag.Inline]
private func lift!{T}(line: [..] T, length, phase: u64)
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

private func copyFloatBand!{T}(target: [..] T, from: [..] const f32, coefficient: f32)
    when T == f32 or T == s32
{
    let scale  = Math.Simd.splat(coefficient)
    let count  = target.count
    let groups = count / 4
    for i in groups
    {
        Slice.storeAt(target, i * 4, scale * Slice.loadAt!{Math.Simd.F32x4}(from, i * 4))
    }

    for i in groups * 4 until count
    {
        target[i] = cast #bit(T, from[i] * coefficient)
    }
}

// Both bands keep a mirrored slot on each side: coefficient `i` is at `i + 1`.
private func liftFloatBand(target, other: [..] f32, targetCount, count, phase: u64, coefficient: f32)
{
    other[0]         = other[1]
    other[count + 1] = other[count]
    let groups = targetCount / 4
    let factor = Math.Simd.splat(coefficient)
    for group in groups
    {
        let i = group * 4
        let a = Slice.loadAt!{Math.Simd.F32x4}(other, i + phase)
        let b = Slice.loadAt!{Math.Simd.F32x4}(other, i + phase + 1)
        Slice.storeAt(target, i + 1, Slice.loadAt!{Math.Simd.F32x4}(target, i + 1) + factor * (a + b))
    }

    for i in groups * 4 until targetCount
    {
        target[i + 1] += coefficient * (other[i + phase] + other[i + phase + 1])
    }
}

private func interleaveFloatRow(row, first, second: [..] f32, width: u64)
{
    let pairs  = width / 2
    let groups = pairs / 4
    for group in groups
    {
        let i     = group * 4
        let left  = Slice.loadAt!{Math.Simd.U32x4}(first, i + 1)
        let right = Slice.loadAt!{Math.Simd.U32x4}(second, i + 1)
        Slice.storeAt(row, i * 2, Math.Simd.interleaveLow(left, right))
        Slice.storeAt(row, i * 2 + 4, Math.Simd.interleaveHigh(left, right))
    }

    for i in groups * 4 until pairs
    {
        row[i * 2]     = first[i + 1]
        row[i * 2 + 1] = second[i + 1]
    }

    if width & 1
    {
        row[width - 1] = first[pairs + 1]
    }
}

private func reconstructFloatRows(rows: [..] f32, stride, width, phase: u64, scratch: [..] f32)
{
    let low      = lowCount(width, phase)
    let high     = width - low
    let lowBand  = scratch[until low + 2]
    let highBand = scratch[low + 2 until low + high + 4]
    for y in rows.count / stride
    {
        let row = rows[y * stride until y * stride + width]
        copyFloatBand(lowBand[1 until low + 1], row[until low], WaveletScale)
        copyFloatBand(highBand[1 until high + 1], row[low until width], WaveletInvScale)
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
private func scalarLow53(row: [..] const s32, low, i, highCount, phase: u64)->s32 fail
{
    let next  = i + phase
    let left  = next ? Math.min(next - 1, highCount - 1) : 0_u64
    let right = Math.min(next, highCount - 1)
    let sum   = cast(s64, row[low + left]) + row[low + right]
    return try narrow!{s32, s64}(cast(s64, row[i]) - ((sum + 2) >> 2))
}

// `lowBand` keeps a mirrored slot on each side: coefficient `i` is at `i + 1`.
private func reconstructIntegerRows!{Fast: bool}(rows: [..] s32, stride, width, phase: u64, lowBand: [..] s32) fail
{
    let low        = lowCount(width, phase)
    let high       = width - low
    let first      = 1 - phase
    let groups     = Math.min(low - first, high - 1) / 4
    let pairs      = width / 2
    let pairGroups = pairs / 4
    let shift      = 1 - phase
    for y in rows.count / stride
    {
        let row      = rows[y * stride until y * stride + width]
        let rawHigh  = row[low until width]
        var overflow = Math.Simd.splat(0_s32)
        if first
        {
            lowBand[1] = try scalarLow53(row, low, 0, high, phase)
        }

        for group in groups
        {
            let index    = group * 4 + first
            let lowValue = Slice.loadAt!{Math.Simd.S32x4}(row, index)
            let left     = Slice.loadAt!{Math.Simd.S32x4}(rawHigh, group * 4)
            let right    = Slice.loadAt!{Math.Simd.S32x4}(rawHigh, group * 4 + 1)
            Slice.storeAt(lowBand, index + 1, lift53Vector!{true, Fast}(lowValue, left, right, ref overflow))
        }

        for index in first + groups * 4 until low
        {
            lowBand[index + 1] = try scalarLow53(row, low, index, high, phase)
        }

        lowBand[0]       = lowBand[1]
        lowBand[low + 1] = lowBand[low]

        // Forward interleaving consumes each original high-pass value before overwriting it.
        for group in pairGroups
        {
            let index      = group * 4
            let evenValues = Slice.loadAt!{Math.Simd.S32x4}(lowBand, index + 1)
            let oddValues  = lift53Vector!{false, Fast}(Slice.loadAt!{Math.Simd.S32x4}(rawHigh, index),
                                                        Slice.loadAt!{Math.Simd.S32x4}(lowBand, index + shift),
                                                        Slice.loadAt!{Math.Simd.S32x4}(lowBand, index + shift + 1), ref overflow)
            let left  = cast #bit(Math.Simd.U32x4, phase ? oddValues : evenValues)
            let right = cast #bit(Math.Simd.U32x4, phase ? evenValues : oddValues)
            Slice.storeAt(row, index * 2, Math.Simd.interleaveLow(left, right))
            Slice.storeAt(row, index * 2 + 4, Math.Simd.interleaveHigh(left, right))
        }

        for index in pairGroups * 4 until pairs
        {
            let sum = cast(s64, lowBand[index + shift]) + lowBand[index + shift + 1]
            let odd = try narrow!{s32, s64}(cast(s64, rawHigh[index]) + (sum >> 1))
            row[index * 2 + phase]     = lowBand[index + 1]
            row[index * 2 + 1 - phase] = odd
        }

        if width & 1
        {
            if phase
            {
                row[width - 1] = try narrow!{s32, s64}(cast(s64, rawHigh[pairs]) + lowBand[pairs])
            }
            else
            {
                row[width - 1] = lowBand[pairs + 1]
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

// Reconstructs whole rows of `stride` samples, of which the first `width` belong to the level.
// `line` and `band` are the scratch buffers of the caller's lane.
private func reconstructRows!{T, Scratch, Fast: bool}(rows: [..] T, stride, width, phase: u64, line: [..] Scratch, band: [..] s32) fail
{
    let height = rows.count / stride

    // Wide coefficients use only the scalar lifting below.
    if width >= 16 and T != s64
    {
        #static if T == s32
        {
            try reconstructIntegerRows!{Fast}(rows, stride, width, phase, band)
        }
        else
        {
            #static if T == f32
            {
                reconstructFloatRows(rows, stride, width, phase, line)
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
                rows[y * stride] /= 2
            }
        }

        return
    }

    let low = lowCount(width, phase)
    for y in height
    {
        let row = rows[y * stride until y * stride + width]
        for i in low
        {
            line[2 * i + phase + 1] = cast(Scratch, row[i])
        }

        for i in width - low
        {
            line[2 * i + (1 - phase) + 1] = cast(Scratch, row[i + low])
        }

        lift(line, width, phase)
        #static if T == Scratch
        {
            Slice.copy(row, line[1 until width + 1])
        }
        else
        {
            for i in width
            {
                row[i] = try narrow!{T, Scratch}(line[i + 1])
            }
        }
    }
}

// The scratch holds one vector of four coefficients every two of its elements.
private func reconstructIntegerColumns!{Fast: bool}(columns: Swag.Tile!{s32}, blocks, height, phase: u64, scratch: [..] s64) fail
{
    using Math.Simd
    const VectorsPerBlock = ColumnBlockWidth / 4
    let low      = lowCount(height, phase)
    let lastHigh = height - low - 1
    let endsHigh = ((height - 1) & 1) != phase
    var block: u64
    while block < blocks
    {
        let count     = Math.min(VectorsPerBlock, blocks - block)
        let base      = block * 4
        var previousLow:  [VectorsPerBlock] S32x4
        var previousHigh: [VectorsPerBlock] S32x4
        var overflow  = splat(0_s32)
        let firstLow  = columns[0]
        let firstHigh = columns[low]
        let nextHigh  = columns[low + Math.min(phase, lastHigh)]
        for lane in count
        {
            let start   = base + lane * 4
            let delta   = Slice.loadAt!{S32x4}(firstHigh, start)
            let right   = Slice.loadAt!{S32x4}(nextHigh, start)
            let initial = lift53Vector!{true, Fast}(Slice.loadAt!{S32x4}(firstLow, start), delta, right, ref overflow)
            Slice.storeAt(scratch, (phase * count + lane) * 2, initial)
            if phase
            {
                Slice.storeAt(scratch, lane * 2, lift53Vector!{false, Fast}(delta, initial, initial, ref overflow))
            }

            previousLow[lane]  = initial
            previousHigh[lane] = right
        }

        for row in 1 until low
        {
            let source     = columns[row]
            let high       = columns[low + Math.min(row + phase, lastHigh)]
            let lowOutput  = (2 * row + phase) * count
            let highOutput = lowOutput - count
            for lane in count
            {
                let delta = previousHigh[lane]
                let right = Slice.loadAt!{S32x4}(high, base + lane * 4)
                let next  = lift53Vector!{true, Fast}(Slice.loadAt!{S32x4}(source, base + lane * 4), delta, right, ref overflow)
                Slice.storeAt(scratch, (highOutput + lane) * 2, lift53Vector!{false, Fast}(delta, previousLow[lane], next, ref overflow))
                Slice.storeAt(scratch, (lowOutput + lane) * 2, next)
                previousLow[lane]  = next
                previousHigh[lane] = right
            }
        }

        if endsHigh
        {
            let target = (height - 1) * count
            for lane in count
            {
                let previous = previousLow[lane]
                Slice.storeAt(scratch, (target + lane) * 2, lift53Vector!{false, Fast}(previousHigh[lane], previous, previous, ref overflow))
            }
        }

        #static if not Fast
        {
            if bitmask(overflow < splat(0_s32))
            {
                fail InvalidFormatError{"JPEG 2000 inverse wavelet coefficient exceeds its signed range"}
            }
        }

        for row in height
        {
            let target = columns[row]
            let source = row * count
            for lane in count
            {
                Slice.storeAt(target, base + lane * 4, Slice.loadAt!{S32x4}(scratch, (source + lane) * 2))
            }
        }

        block += count
    }
}

private func reconstructFloatColumns(columns: Swag.Tile!{f32}, blocks, height, phase, pitch: u64, lines: [..] Math.Simd.F32x4)
{
    const VectorsPerBlock = ColumnBlockWidth / 4
    let low  = lowCount(height, phase)
    let high = height - low
    var block: u64
    while block < blocks
    {
        let count = Math.min(VectorsPerBlock, blocks - block)
        let base  = block * 4
        for row in low
        {
            let source = columns[row]
            let target = 2 * row + phase + 1
            for lane in count
            {
                lines[lane * pitch + target] = Slice.loadAt!{Math.Simd.F32x4}(source, base + lane * 4)
            }
        }

        for row in high
        {
            let source = columns[row + low]
            let target = 2 * row + (1 - phase) + 1
            for lane in count
            {
                lines[lane * pitch + target] = Slice.loadAt!{Math.Simd.F32x4}(source, base + lane * 4)
            }
        }

        for lane in count
        {
            lift97(lines[lane * pitch until lane * pitch + height + 2], height, phase)
        }

        for row in height
        {
            let target = columns[row]
            for lane in count
            {
                Slice.storeAt(target, base + lane * 4, lines[lane * pitch + row + 1])
            }
        }

        block += count
    }
}

// Reconstructs the first `width` columns of a tile, whose rows are `columns[row]`.
private func reconstructColumns!{T, Scratch, Fast: bool}(columns: Swag.Tile!{T}, width, height, phase: u64, scratch: [..] Scratch, vectors: [..] Math.Simd.F32x4, pitch: u64) fail
{
    if height == 1
    {
        if phase
        {
            let row = columns[0]
            for x in width
            {
                row[x] /= 2
            }
        }

        return
    }

    let blocks = T == s64 ? 0_u64 : width / 4
    if blocks
    {
        #static if T == s32
        {
            try reconstructIntegerColumns!{Fast}(columns, blocks, height, phase, scratch)
        }
        else
        {
            #static if T == f32
            {
                reconstructFloatColumns(columns, blocks, height, phase, pitch, vectors)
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
            let input  = columns[row][x until x + count]
            let target = 2 * row + phase + 1
            for lane in count
            {
                scratch[lane * pitch + target] = cast(Scratch, input[lane])
            }
        }

        for row in height - low
        {
            let input  = columns[row + low][x until x + count]
            let target = 2 * row + (1 - phase) + 1
            for lane in count
            {
                scratch[lane * pitch + target] = cast(Scratch, input[lane])
            }
        }

        for lane in count
        {
            lift(scratch[lane * pitch until lane * pitch + height + 2], height, phase)
        }

        for row in height
        {
            let output = columns[row][x until x + count]
            for lane in count
            {
                output[lane] = try narrow!{T, Scratch}(scratch[lane * pitch + row + 1])
            }
        }

        x += count
    }
}

// Takes the scratch of the kernels without zeroing it: most of a large one is never touched, and zeroing it costs more than lifting a
// narrow plane.
private func allocScratch!{T}(scratch: *Array!{T}, count: u64)
{
    #[Swag.Trusted("The elements are numbers, and each kernel writes those that it reads")]
    {
        scratch.resizeUninitialized(count)
    }
}

// Large levels are split between workers. Rows are independent of each other, and so are columns.
private func synthesize!{T, Scratch, Fast: bool}(coefficients: [..] T, width, height, x0, y0, levels: u32, useWorkers: bool) fail
    where lends coefficients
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

    // Horizontal lines reuse the scratch of the columns, which work in cache-sized blocks.
    let most  = useWorkers ? laneCount(coefficients.count) : 1_u32
    let pitch = (Math.max(stride, cast(u64, height)) + 4 + 31) / 32 * 32     // Lanes share no cache line
    let total = pitch * Math.min(ColumnBlockWidth, stride)

    // Each lane of rows takes `pitch` values. The calling task lifts its columns in `total` of them, and in one lane of vectors for each
    // of its column groups for a float plane, where `total` only serves the three columns at most that are left. A column task has its
    // own: `pitch * 4` vectors for a float plane, and `total` values for another. The sizes stay close to what is used: the allocator
    // does not always keep a larger block for the next plane.
    var scratch: Array!{Scratch}
    allocScratch(ref scratch, T == f32 ? pitch * Math.max(3_u64, cast(u64, most)) : Math.max(total, pitch * most))
    var bands: Array!{s32}
    allocScratch(ref bands, T == s32 ? pitch * most : cast(u64, most))
    var vectors: Array!{Math.Simd.F32x4}
    allocScratch(ref vectors, T == f32 ? pitch * Math.clamp(stride / 4, 1, 4) : 1_u64)
    var taskScratch: Array!{Scratch}
    allocScratch(ref taskScratch, T == f32 ? 1_u64 : total * (most - 1))
    var taskVectors: Array!{Math.Simd.F32x4}
    allocScratch(ref taskVectors, T == f32 ? pitch * 4 * (most - 1) : 1_u64)

    for level in levels
    {
        let shift       = levels - level - 1
        let bias        = (1_u64 << shift) - 1
        let x           = (cast(u64, x0) + bias) >> shift
        let y           = (cast(u64, y0) + bias) >> shift
        let levelWidth  = ((xLimit + bias) >> shift) - x
        let levelHeight = ((yLimit + bias) >> shift) - y
        if not levelWidth or not levelHeight
        {
            continue
        }

        let lanes = most > 1 ? laneCount(levelWidth * levelHeight) : 1_u32
        let plane = coefficients[until levelHeight * stride]

        if lanes == 1
        {
            try reconstructRows!{T, Scratch, Fast}(plane, stride, levelWidth, x & 1, scratch.toSlice()[until pitch], bands.toSlice()[until T == s32 ? pitch : 1_u64])
        }
        else
        {
            try reconstructRowLanes!{T, Scratch, Fast}(plane, stride, levelWidth, x & 1, scratch.toSlice(), bands.toSlice(), pitch, lanes)
        }

        // Whole column blocks keep every column on the same code path for any lane count.
        let blocks     = (levelWidth + ColumnBlockWidth - 1) / ColumnBlockWidth
        let chunk      = (blocks + lanes - 1) / lanes * ColumnBlockWidth
        let ownScratch = scratch.toSlice()[until T == f32 ? pitch * 3 : total]
        let ownVectors = vectors.toSlice()
        if chunk >= levelWidth
        {
            let columns = Swag.tilesOf(plane, stride, cast(u32, chunk), cast(u32, levelHeight))
            try reconstructColumns!{T, Scratch, Fast}(columns[0], levelWidth, levelHeight, y & 1, ownScratch, ownVectors, pitch)
        }
        else
        {
            #static if T == f32
            {
                if y & 1
                {
                    try reconstructColumnLanes!{T, Scratch, Math.Simd.F32x4, Fast, 1}(plane, stride, levelWidth, levelHeight, chunk, ownScratch,
                                                                                      ownVectors, taskVectors.toSlice(), pitch * 4, pitch)
                }
                else
                {
                    try reconstructColumnLanes!{T, Scratch, Math.Simd.F32x4, Fast, 0}(plane, stride, levelWidth, levelHeight, chunk, ownScratch,
                                                                                      ownVectors, taskVectors.toSlice(), pitch * 4, pitch)
                }
            }
            else
            {
                if y & 1
                {
                    try reconstructColumnLanes!{T, Scratch, Scratch, Fast, 1}(plane, stride, levelWidth, levelHeight, chunk, ownScratch,
                                                                              ownVectors, taskScratch.toSlice(), total, pitch)
                }
                else
                {
                    try reconstructColumnLanes!{T, Scratch, Scratch, Fast, 0}(plane, stride, levelWidth, levelHeight, chunk, ownScratch,
                                                                              ownVectors, taskScratch.toSlice(), total, pitch)
                }
            }
        }
    }
}

// The calling task takes the last lane of rows, and each other lane has a task.
private func reconstructRowLanes!{T, Scratch, Fast: bool}(plane: [..] T, stride, width, phase: u64, scratch: [..] Scratch, bands: [..] s32, pitch: u64, lanes: u32) fail
    where lends plane
    where lends scratch
    where lends bands
{
    var rows      = Swag.lanesOf(plane, stride, lanes)
    let count     = rows.count()
    var lines     = Swag.lanesOf(scratch[until pitch * count], pitch, count)
    var lineBands = Swag.lanesOf(bands[until T == s32 ? pitch * count : count], T == s32 ? pitch : 1_u64, count)

    // A task has room for 64 bytes of captures.
    let stride32 = cast(u32, stride)
    let width32  = cast(u32, width)
    let phase32  = cast(u32, phase)
    var group: Swag.TaskGroup
    for _ in 1 until count
    {
        let own  = rows.take()
        let line = lines.take()
        let band = lineBands.take()
        group.spawn(func|own, line, band, stride32, width32, phase32|() fail
        {
            try reconstructRows!{T, Scratch, Fast}(own, stride32, width32, phase32, line, band)
        })
    }

    try reconstructRows!{T, Scratch, Fast}(rows.take(), stride, width, phase, lines.take(), lineBands.take())
    try group.join()
}

// Each lane has one tile of `chunk` columns, over the whole height of the level. The calling task takes the last one, which alone can
// have columns that do not fill a vector, with `scratch` and `vectors`. Each other one has `unit` elements of `buffers`, which are the
// vectors of a float plane and the scratch of another. The parity is a generic argument, so that a task has room for its captures.
private func reconstructColumnLanes!{T, Scratch, Buffer, Fast: bool, Phase: u64}(plane: [..] T, stride, width, height, chunk: u64, scratch: [..] Scratch, vectors: [..] Math.Simd.F32x4, buffers: [..] Buffer, unit, pitch: u64) fail
    where lends plane
    where lends scratch
    where lends vectors
    where lends buffers
{
    let tiles = Swag.tilesOf(plane, stride, cast(u32, chunk), cast(u32, height))
    let lanes = (width + chunk - 1) / chunk
    var runs  = tiles.runs(tiles.count())
    var parts = Swag.lanesOf(buffers[until unit * (lanes - 1)], unit, cast(u32, lanes - 1))
    var group: Swag.TaskGroup
    for _ in 0 until lanes - 1
    {
        // All the tiles but the last one have `chunk` columns.
        let run  = runs.take()
        let part = parts.take()
        group.spawn(func|run, part|() fail
        {
            let columns = run[0]
            #static if T == f32
            {
                var unused: Array!{Scratch}
                try reconstructColumns!{T, Scratch, Fast}(columns, columns.width(), columns.count(), Phase, unused.toSlice(), part, columns.count() + 2)
            }
            else
            {
                var unused: Array!{Math.Simd.F32x4}
                try reconstructColumns!{T, Scratch, Fast}(columns, columns.width(), columns.count(), Phase, part, unused.toSlice(), columns.count() + 2)
            }
        })
    }

    try reconstructColumns!{T, Scratch, Fast}(runs.take()[0], width - (lanes - 1) * chunk, height, Phase, scratch, vectors, pitch)
    try group.join()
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
        let values = Slice.loadAt!{Math.Simd.S32x4}(coefficients, group * 4)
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
    where lends coefficients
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
    where lends coefficients
{
    try synthesize!{s64, s64, false}(coefficients, width, height, x0, y0, levels, useWorkers)
}

// Input coefficients are dequantized with the nominal subband gains 0/1/1/2.
// Lifting uses the standard K and reciprocal K normalization.
internal func inverse97(coefficients: [..] f32, width, height, x0, y0, levels: u32, useWorkers = false) fail
    where lends coefficients
{
    try synthesize!{f32, f32, false}(coefficients, width, height, x0, y0, levels, useWorkers)
}

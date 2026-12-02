//! Format: JPEG 2000 inverse discrete wavelet transform (ITU-T T.800 Annex F).
//! Role: Reconstructs tile-component samples from recursively packed LL, HL, LH and HH bands.
//
#global namespace Jp2

using Swag, Core, Core.Errors

private const WaveletScale = 1.230174104914001_f32
private const WaveletInvScale = 1.0_f32 / WaveletScale
private const Alpha = -1.586134342059924_f32
private const Beta  = -0.052980118572961_f32
private const Gamma = 0.882911075530934_f32
private const Delta = 0.443506852043971_f32

private const MaxDecompositions = 32
private const ColumnBlockWidth = 16_u64

// JPEG 2000 alternates sample parity on the absolute component grid. These counts
// therefore differ by one when an odd-length line starts at an odd coordinate.
#[Swag.Inline]
private func lowCount(length, phase: u64)->u64 => (length + 1 - phase) / 2

#[Swag.Inline]
private func(T) mirrorEndpoints(line: [*] T, length: u64)
{
    // One reflected sample suffices for each lifting stage, since it updates only one parity.
    (line - 1)[0] = line[1]
    line[length] = line[length - 2]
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
private func(T) liftFloat(line: [*] T, length, phase: u64, coefficient: f32)
{
    mirrorEndpoints(line, length)
    for i in lowCount(length, phase)
    {
        let at = line + 2 * i + phase
        at[0] += coefficient * ((at - 1)[0] + at[1])
    }
}

private func(T) lift97(line: [*] T, length, phase: u64)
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

    liftFloat(line, length, phase, -Delta)
    liftFloat(line, length, 1 - phase, -Gamma)
    liftFloat(line, length, phase, -Beta)
    liftFloat(line, length, 1 - phase, -Alpha)
}

#[Swag.Inline]
private func(T) lift(line: [*] T, length, phase: u64)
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
private func(T, Scratch) narrow(value: Scratch)->T fail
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
private func(Update: bool) lift53Vector(before, left, right: Math.Simd.S32x4, overflow: *Math.Simd.S32x4)->Math.Simd.S32x4
{
    // These identities avoid an overflow in the sum of two signed samples.
    let middle = averageFloor(left, right)
    #static if Update
    {
        let correction = (middle >> 1) + (middle & 1)
        let after = before - correction
        overflow[] |= (before ^ correction) & (before ^ after)
        return after
    }
    else
    {
        let after = before + middle
        overflow[] |= (before ^ after) & (middle ^ after)
        return after
    }
}

private func(T) copyBand(target: [*] T, from: const [*] T, count: u64, coefficient: f32)
{
    #static if T == f32
    {
        let step = Math.Simd.splat(coefficient)
        let groups = count / 4
        for i in groups
        {
            Math.Simd.store(target + i * 4, step * Math.Simd.load(from + i * 4))
        }
        for i in groups * 4 until count
        {
            target[i] = from[i] * coefficient
        }
    }
    else
    {
        Memory.copy(target, from, count * #sizeof(T))
    }
}

private func(T, Update: bool) liftBand(target, other: [*] T, targetCount, count, phase: u64, coefficient: f32) fail
{
    (other - 1)[0] = other[0]
    other[count] = other[count - 1]
    let neighbor = other + phase - 1
    let groups = targetCount / 4
    #static if T == s32
    {
        var overflow = Math.Simd.splat(0_s32)
        for group in groups
        {
            let i = group * 4
            let a = Math.Simd.load(neighbor + i)
            let b = Math.Simd.load(neighbor + i + 1)
            Math.Simd.store(target + i, lift53Vector!{Update}(Math.Simd.load(target + i), a, b, &overflow))
        }

        if Math.Simd.bitmask(overflow < Math.Simd.splat(0_s32))
        {
            fail InvalidFormatError{"JPEG 2000 inverse wavelet coefficient exceeds its signed range"}
        }

        for i in groups * 4 until targetCount
        {
            let sum = cast(s64, neighbor[i]) + neighbor[i + 1]
            let value = Update ? cast(s64, target[i]) - ((sum + 2) >> 2) : cast(s64, target[i]) + (sum >> 1)
            target[i] = try narrow!{s32, s64}(value)
        }
    }
    else
    {
        let factor = Math.Simd.splat(coefficient)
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
}

private func(T) interleaveRow(row, first, second: [*] T, width: u64)
{
    let pairs = width / 2
    let groups = pairs / 4
    let destination = cast([*] u32, row)
    for group in groups
    {
        let i = group * 4
        let left  = Math.Simd.load(cast(const [*] u32, first + i))
        let right = Math.Simd.load(cast(const [*] u32, second + i))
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

private func(T) reconstructWideRows(matrix: [*] T, stride, width, height, phase: u64, scratch: [*] T) fail
{
    let low = lowCount(width, phase)
    let high = width - low
    let lowBand  = scratch + 1
    let highBand = lowBand + low + 2
    for y in height
    {
        let row = matrix + y * stride
        copyBand(lowBand, row, low, WaveletScale)
        copyBand(highBand, row + low, high, WaveletInvScale)
        try liftBand!{T, true}(lowBand, highBand, low, high, phase, -Delta)
        try liftBand!{T, false}(highBand, lowBand, high, low, 1 - phase, -Gamma)
        #static if T == f32
        {
            try liftBand!{T, true}(lowBand, highBand, low, high, phase, -Beta)
            try liftBand!{T, false}(highBand, lowBand, high, low, 1 - phase, -Alpha)
        }

        let first = phase ? highBand : lowBand
        let second = phase ? lowBand : highBand
        interleaveRow(row, first, second, width)
    }
}

private func(T, Scratch) reconstructRows(matrix: [*] T, stride, width, height, phase: u64, line: [*] Scratch) fail
{
    if width >= 16
    {
        try reconstructWideRows(matrix, stride, width, height, phase, cast([*] T, line - 1))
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

private func lift53Columns(line: [*] Math.Simd.S32x4, length, phase: u64) fail
{
    let low = lowCount(length, phase)
    var overflow = Math.Simd.splat(0_s32)
    mirrorEndpoints(line, length)
    for i in low
    {
        let at = line + 2 * i + phase
        at[0] = lift53Vector!{true}(at[0], (at - 1)[0], at[1], &overflow)
    }

    mirrorEndpoints(line, length)
    for i in length - low
    {
        let at = line + 2 * i + (1 - phase)
        at[0] = lift53Vector!{false}(at[0], (at - 1)[0], at[1], &overflow)
    }

    if Math.Simd.bitmask(overflow < Math.Simd.splat(0_s32))
    {
        fail InvalidFormatError{"JPEG 2000 inverse wavelet coefficient exceeds its signed range"}
    }
}

private func(T, Vector) reconstructColumnVectors(matrix: [*] T, stride, blocks, height, phase, pitch: u64, line: [*] Vector) fail
{
    const VectorsPerBlock = ColumnBlockWidth / 4
    let low = lowCount(height, phase)
    let high = height - low
    var block: u64
    while block < blocks
    {
        let count = Math.min(VectorsPerBlock, blocks - block)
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
            #static if T == s32
            {
                try lift53Columns(buffer, height, phase)
            }
            else
            {
                lift97(buffer, height, phase)
            }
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

private func(T, Scratch) reconstructColumns(matrix: [*] T, stride, width, height, phase: u64, scratch: [*] Scratch, pitch: u64) fail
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

    let blocks = width / 4
    if blocks
    {
        let storage = scratch - 1
        #static if T == s32
        {
            try reconstructColumnVectors(matrix, stride, blocks, height, phase, pitch, cast([*] Math.Simd.S32x4, storage) + 1)
        }
        else
        {
            try reconstructColumnVectors(matrix, stride, blocks, height, phase, pitch, cast([*] Math.Simd.F32x4, storage) + 1)
        }
    }

    let low = lowCount(height, phase)
    var x = blocks * 4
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

private func(T, Scratch) synthesize(coefficients: [..] T, width, height, x0, y0, levels: u32) fail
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
    let pitch = Math.max(stride, cast(u64, height)) + 2
    let total = pitch * Math.min(ColumnBlockWidth, stride)
    var scratch: Array!{Scratch}
    scratch.grow(total)
    scratch.count = total
    let line = scratch.storage() + 1
    for level in levels
    {
        let shift = levels - level - 1
        let bias  = (1_u64 << shift) - 1
        let left  = (cast(u64, x0) + bias) >> shift
        let top   = (cast(u64, y0) + bias) >> shift
        let w     = ((xLimit + bias) >> shift) - left
        let h     = ((yLimit + bias) >> shift) - top
        if not w or not h
        {
            continue
        }

        try reconstructRows(coefficients.buffer, stride, w, h, left & 1, line)
        try reconstructColumns(coefficients.buffer, stride, w, h, top & 1, line, pitch)
    }
}

// Coefficients are signed integer quadrants with full tile stride. On success the plane
// contains top-down spatial samples, before the component's level shift or color transform.
internal func inverse53(coefficients: [..] s32, width, height, x0, y0, levels: u32) fail
{
    try synthesize!{s32, s64}(coefficients, width, height, x0, y0, levels)
}

// Input coefficients are dequantized with the nominal subband gains 0/1/1/2.
// Lifting uses the standard K and reciprocal K normalization.
internal func inverse97(coefficients: [..] f32, width, height, x0, y0, levels: u32) fail
{
    try synthesize!{f32, f32}(coefficients, width, height, x0, y0, levels)
}

#global #[Swag.StrictSafety]
//! Format: H.264/AVC decoder component.
//! Role: This file owns motion compensation and weighted prediction for the 9- and 10-bit pictures, whose samples take 16 bits.
//
#global namespace H264
#global internal

using Core, Core.Math

// Section 8.4.2 as `inter.swg` applies it to bytes. The strides count samples, blocks are two, four,
// eight or sixteen samples wide, and every kernel handles four of them at a time in 32-bit lanes.

// Stores a group of four samples, or the only two of a narrow chroma block.
#[Swag.Inline]
private func storeDeepGroup(destination: [..] u16, offset: u64, values: Simd.S32x4, width: s32, maximum: s32)
{
    if width == 2
    {
        let limited = max(min(values, Simd.splat(maximum)), Simd.splat(0_s32))
        Core.Slice.storeAt(destination, offset, cast #bit(Simd.U32x4, Simd.packSigned(limited, limited))[0])
        return
    }

    storeDeep4(destination, offset, values, maximum)
}

#[Swag.Inline]
private func tapDeep(a, b, c, d, e, f: Simd.S32x4)->Simd.S32x4 => (((c + d) << 2) - (b + e)) * 5 + a + f

// Interpolates the half samples between columns, or between rows when `step` is the stride.
// `source` starts two steps before the block.
private func halfDeep(destination: [..] u16, source: [..] const u16, stride, step: u64, width, height: s32, maximum: s32)
{
    for row in cast(u64, height)
    {
        for group in cast(u64, width + 3) / 4
        {
            let column = group * 4
            let at     = row * stride + column
            let sum    = tapDeep(loadDeep4(source, at), loadDeep4(source, at + step), loadDeep4(source, at + 2 * step), loadDeep4(source, at + 3 * step), loadDeep4(source, at + 4 * step), loadDeep4(source, at + 5 * step))
            storeDeep4(destination, row * 16 + column, (sum + 16) >> 5, maximum)
        }
    }
}

// Interpolates the samples halfway along both axes. `source` starts two rows above the block and two
// samples left of it.
private func centerDeep(destination: [..] u16, source: [..] const u16, stride: u64, width, height: s32, maximum: s32)
{
    var sums: [21 * 16] s32
    for row in cast(u64, height + 5)
    {
        for group in cast(u64, width + 3) / 4
        {
            let column = group * 4
            let at     = row * stride + column
            Core.Slice.storeAt(sums, row * 16 + column, tapDeep(loadDeep4(source, at), loadDeep4(source, at + 1), loadDeep4(source, at + 2), loadDeep4(source, at + 3), loadDeep4(source, at + 4), loadDeep4(source, at + 5)))
        }
    }

    for row in cast(u64, height)
    {
        for group in cast(u64, width + 3) / 4
        {
            let column = group * 4
            let at     = row * 16 + column
            let sum    = tapDeep(Core.Slice.loadAt!{Simd.S32x4}(sums, at), Core.Slice.loadAt!{Simd.S32x4}(sums, at + 16), Core.Slice.loadAt!{Simd.S32x4}(sums, at + 32), Core.Slice.loadAt!{Simd.S32x4}(sums, at + 48), Core.Slice.loadAt!{Simd.S32x4}(sums, at + 64), Core.Slice.loadAt!{Simd.S32x4}(sums, at + 80))
            storeDeep4(destination, row * 16 + column, (sum + 512) >> 10, maximum)
        }
    }
}

// Copies a block whose window leaves the padded plane, repeating the samples at its edge. `source`
// holds the padded rows from `firstRow` until `endRow`.
private func copyDeepClamped(destination: [..] u16, pitch: u64, source: [..] const u16, stride: u64, x, y, width, height, planeWidth, firstRow, endRow: s32)
{
    for row in height
    {
        let line = cast(u64, clamp(y + row, firstRow, endRow - 1) - firstRow) * stride
        for column in width
        {
            destination[cast(u64, row) * pitch + cast(u64, column)] = source[line + cast(u64, clamp(x + column, -FramePadding, planeWidth + FramePadding - 1) + FramePadding)]
        }
    }
}

// Copies a block of samples.
func copyDeep(destination: [..] u16, destinationStride: u64, source: [..] const u16, sourceStride: u64, width, height: s32)
{
    for row in cast(u64, height)
    {
        let output = row * destinationStride
        let input  = row * sourceStride
        Core.Slice.copy(destination[output until output + cast(u64, width)], source[input until input + cast(u64, width)])
    }
}

// Averages two predictions of a block.
func averageDeep(destination: [..] u16, destinationStride: u64, first: [..] const u16, firstStride: u64, second: [..] const u16, secondStride: u64, width, height: s32)
{
    for row in cast(u64, height)
    {
        let output = row * destinationStride
        let line0  = row * firstStride
        let line1  = row * secondStride
        if width >= 8
        {
            for group in cast(u64, width) / 8
            {
                let column = group * 8
                Core.Slice.storeAt(destination, output + column, Simd.average(Core.Slice.loadAt!{Simd.U16x8}(first, line0 + column), Core.Slice.loadAt!{Simd.U16x8}(second, line1 + column)))
            }

            continue
        }

        for column in cast(u64, width)
        {
            destination[output + column] = cast(u16, (cast(u32, first[line0 + column]) + second[line1 + column] + 1) >> 1)
        }
    }
}

// Predicts one block of a full-size plane, section 8.4.2.2.1. `x` and `y` state the whole sample.
func compensateDeepLuma(destination: [..] u16, destinationStride: u64, reference: *Frame, plane: u32, x, y, fracX, fracY, width, height: s32)
{
    let planeWidth = reference.mbWidth * 16
    let maximum    = maximumSample!{u16}(reference.bitDepth)
    let pitch      = reference.planeStride(plane)
    let rows       = reference.lumaRows!{u16}(plane)
    var window: [21 * 24] u16

    // The window of the block starts two rows above it and two samples left of it.
    var area   = rows
    var stride = pitch
    if x - 2 < -FramePadding or
       y - 2 < reference.firstRow or
       x + 19 > planeWidth + FramePadding or
       y + height + 3 > reference.lumaEndRow
    {
        copyDeepClamped(window, 24, rows, pitch, x - 2, y - 2, width + 5, height + 5, planeWidth, reference.firstRow, reference.lumaEndRow)
        area   = window
        stride = 24
    }
    else
    {
        let start = cast(u64, y - 2 - reference.firstRow) * pitch + cast(u64, x - 2 + FramePadding)
        area = rows[start until start + cast(u64, height + 4) * pitch + cast(u64, width + 5)]
    }

    let full = area[2 * stride + 2 until]
    if fracX == 0 and fracY == 0
    {
        copyDeep(destination, destinationStride, full, stride, width, height)
        return
    }

    // Each other position is one of the three half samples, or the average of two of its neighbors
    // among them and the whole samples.
    var first, second: [16 * 16] u16
    let right = fracX == 3 ? 1_u64 : 0_u64
    let below = fracY == 3 ? stride : 0_u64

    // Where the horizontal and the vertical filters start for the full sample.
    let across = area[2 * stride until]
    let down   = area[2 until]
    if fracX == 2 and fracY == 2
    {
        centerDeep(first, area, stride, width, height, maximum)
        copyDeep(destination, destinationStride, first, 16, width, height)
        return
    }

    if fracY == 0 or fracX == 0
    {
        let isRow = fracY == 0
        halfDeep(first, isRow ? across : down, stride, isRow ? 1_u64 : stride, width, height, maximum)
        if (isRow ? fracX : fracY) == 2
        {
            copyDeep(destination, destinationStride, first, 16, width, height)
        }
        else
        {
            averageDeep(destination, destinationStride, first, 16, full[right + below until], stride, width, height)
        }

        return
    }

    if fracX == 2
    {
        halfDeep(first, across[below until], stride, 1, width, height, maximum)
        centerDeep(second, area, stride, width, height, maximum)
    }
    else if fracY == 2
    {
        halfDeep(first, down[right until], stride, stride, width, height, maximum)
        centerDeep(second, area, stride, width, height, maximum)
    }
    else
    {
        halfDeep(first, across[below until], stride, 1, width, height, maximum)
        halfDeep(second, down[right until], stride, stride, width, height, maximum)
    }

    averageDeep(destination, destinationStride, first, 16, second, 16, width, height)
}

// Predicts one block of a subsampled colour plane, section 8.4.2.2.2, from eighths of a sample.
func compensateDeepChroma(destination: [..] u16, destinationStride: u64, reference: *Frame, plane: u32, x, y, fracX, fracY, width, height: s32)
{
    let planeWidth = reference.mbWidth * 8
    let maximum    = maximumSample!{u16}(reference.bitDepth)
    let pitch      = reference.strideChroma
    let rows       = reference.chromaRows!{u16}(plane)
    var window: [17 * 12] u16
    var area   = rows
    var stride = pitch
    if x < -FramePadding or
       y < reference.firstRow or
       x + 17 > planeWidth + FramePadding or
       y + height + 1 > reference.chromaEndRow
    {
        copyDeepClamped(window, 12, rows, pitch, x, y, width + 1, height + 1, planeWidth, reference.firstRow, reference.chromaEndRow)
        area   = window
        stride = 12
    }
    else
    {
        // Every group reads four samples and the one after them, in a narrow block too.
        let start = cast(u64, y - reference.firstRow) * pitch + cast(u64, x + FramePadding)
        area = rows[start until start + cast(u64, height) * pitch + cast(u64, width + 3) / 4 * 4 + 1]
    }

    let w00 = (8 - fracX) * (8 - fracY)
    let w10 = fracX * (8 - fracY)
    let w01 = (8 - fracX) * fracY
    let w11 = fracX * fracY
    for row in cast(u64, height)
    {
        for group in cast(u64, width + 3) / 4
        {
            let column = group * 4
            let at     = row * stride + column
            let sum    = loadDeep4(area, at) * w00 + loadDeep4(area, at + 1) * w10 + loadDeep4(area, at + stride) * w01 + loadDeep4(area, at + stride + 1) * w11
            storeDeepGroup(destination, row * destinationStride + column, (sum + 32) >> 6, width, maximum)
        }
    }
}

// Applies one explicit weight, section 8.4.2.3.2. The source rows are sixteen samples apart.
func weightDeepUni(destination: [..] u16, stride: u64, source: [..] const u16, width, height: s32, logDenom, weight, offset: s32, bitDepth: u32)
{
    let maximum  = maximumSample!{u16}(bitDepth)
    let rounding = logDenom > 0 ? 1_s32 << cast(u32, logDenom - 1) : 0_s32
    let bias     = offset * (1_s32 << (bitDepth - 8))
    for row in cast(u64, height)
    {
        for group in cast(u64, width + 3) / 4
        {
            let column = group * 4
            let value  = ((loadDeep4(source, row * 16 + column) * weight + rounding) >> cast(u32, logDenom)) + bias
            storeDeepGroup(destination, row * stride + column, value, width, maximum)
        }
    }
}

// Combines two predictions with a weight each. The source rows are sixteen samples apart.
func weightDeepBi(destination: [..] u16, stride: u64, first, second: [..] const u16, width, height: s32, logDenom, weight0, weight1, offset0, offset1: s32, bitDepth: u32)
{
    let maximum  = maximumSample!{u16}(bitDepth)
    let rounding = 1_s32 << cast(u32, logDenom)
    let bias     = ((offset0 + offset1) * (1_s32 << (bitDepth - 8)) + 1) >> 1
    for row in cast(u64, height)
    {
        for group in cast(u64, width + 3) / 4
        {
            let column = group * 4
            let sum    = loadDeep4(first, row * 16 + column) * weight0 + loadDeep4(second, row * 16 + column) * weight1
            let value  = ((sum + rounding) >> cast(u32, logDenom + 1)) + bias
            storeDeepGroup(destination, row * stride + column, value, width, maximum)
        }
    }
}

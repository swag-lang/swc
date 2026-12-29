#global #[Swag.StrictSafety]
//! Format: H.264/AVC decoder component.
//! Role: This file owns intra prediction and inverse transforms for the 9- and 10-bit pictures, whose samples take 16 bits.
//
#global namespace H264
#global internal

using Core, Core.Math

// Everything here follows the same sections as the byte kernels of `intra.swg` and `transform.swg`.
// A coefficient of these pictures can exceed 16 bits, so their blocks hold 32-bit values, and a
// transform works in 32-bit lanes.
//
// A block is predicted in its `area`, laid out as `intra.swg` describes it: the block with the row
// above it and the column left of it, so that the block starts at `stride + 1`.

// The largest coefficient magnitude a deep block keeps. No valid stream reaches it, and the
// transforms cannot overflow below it.
const DeepCoefficientLimit = 1_s32 << 20

// Returns the largest sample of a picture. Bytes always hold eight bits, so theirs is a constant.
#[Swag.Inline]
func maximumSample!{T}(bitDepth: u32)->s32 => T == u8 ? 255_s32 : (1_s32 << bitDepth) - 1

// Limits one reconstructed sample to the range of its depth.
#[Swag.Inline]
func clampSample!{T}(value, maximum: s32)->T => cast(T, clamp(value, 0, maximum))

// Limits a coefficient to what its block stores.
#[Swag.Inline]
func clampCoefficient!{C}(value: s64)->C
{
    #static if C == s16
    {
        return cast(s16, clamp(value, -32768_s64, 32767_s64))
    }
    else
    {
        return cast(s32, clamp(value, -DeepCoefficientLimit, DeepCoefficientLimit))
    }
}

// Limits a parsed level to what its block stores.
#[Swag.Inline]
func clampLevel!{C}(level: s32)->C
{
    #static if C == s16
    {
        return cast(s16, clamp(level, -32768, 32767))
    }
    else
    {
        return clamp(level, -DeepCoefficientLimit, DeepCoefficientLimit)
    }
}

// Reads four samples into 32-bit lanes.
#[Swag.Inline]
func loadDeep4(samples: [..] const u16, offset: u64)->Simd.S32x4
{
    return cast #bit(Simd.S32x4, Simd.widenLow(cast #bit(Simd.U16x8, Simd.splat(Core.Slice.loadAt!{u64}(samples, offset)))))
}

// Limits four values to the range of the depth and stores them.
#[Swag.Inline]
func storeDeep4(samples: [..] u16, offset: u64, values: Simd.S32x4, maximum: s32)
{
    let limited = max(min(values, Simd.splat(maximum)), Simd.splat(0_s32))
    let packed  = Simd.packSigned(limited, limited)
    Core.Slice.storeAt(samples, offset, cast #bit(Simd.U64x2, packed)[0])
}

private func fillDeep(destination: [..] u16, stride: u64, width, height: u64, value: s32)
{
    let sample = cast(u16, value)
    for row in height
    {
        for column in width
        {
            destination[row * stride + column] = sample
        }
    }
}

// Copies the row above a block over all of its rows.
private func copyDeepAbove(area: [..] u16, stride: u64, width, height: u64)
{
    for row in height
    {
        for column in width
        {
            area[(row + 1) * stride + 1 + column] = area[1 + column]
        }
    }
}

// Copies the sample left of each row over that row.
private func copyDeepLeft(area: [..] u16, stride: u64, width, height: u64)
{
    for row in height
    {
        let left = (row + 1) * stride
        fillDeep(area[left + 1 until], stride, width, 1, area[left])
    }
}

// Adds an inverse 4x4 core transform, section 8.5.12.2.
func addDeepIdct4x4(destination: [..] u16, stride: u64, block: [..] const s32, maximum: s32)
{
    // The block is stored transposed: each vector is one of its columns.
    var r0 = Core.Slice.loadAt!{Simd.S32x4}(block)
    var r1 = Core.Slice.loadAt!{Simd.S32x4}(block, 4)
    var r2 = Core.Slice.loadAt!{Simd.S32x4}(block, 8)
    var r3 = Core.Slice.loadAt!{Simd.S32x4}(block, 12)
    for pass in 2_u32
    {
        let z0 = r0 + r2
        let z1 = r0 - r2
        let z2 = (r1 >> 1) - r3
        let z3 = r1 + (r3 >> 1)
        r0 = z0 + z3
        r1 = z1 + z2
        r2 = z1 - z2
        r3 = z0 - z3
        if pass == 0
        {
            transposeDeep4()
        }
    }

    addDeepRow4(destination, 0, r0, maximum)
    addDeepRow4(destination, stride, r1, maximum)
    addDeepRow4(destination, 2 * stride, r2, maximum)
    addDeepRow4(destination, 3 * stride, r3, maximum)
}

#[Swag.Inline]
private func addDeepRow4(destination: [..] u16, offset: u64, residual: Simd.S32x4, maximum: s32)
{
    storeDeep4(destination, offset, loadDeep4(destination, offset) + ((residual + 32) >> 6), maximum)
}

// Transposes the caller's four vectors `r0` to `r3`.
#[Swag.Mixin]
private func transposeDeep4()
{
    scope
    {
        let a0 = cast #bit(Simd.U64x2, Simd.interleaveLow(cast #bit(Simd.U32x4, r0), cast #bit(Simd.U32x4, r1)))
        let a1 = cast #bit(Simd.U64x2, Simd.interleaveHigh(cast #bit(Simd.U32x4, r0), cast #bit(Simd.U32x4, r1)))
        let a2 = cast #bit(Simd.U64x2, Simd.interleaveLow(cast #bit(Simd.U32x4, r2), cast #bit(Simd.U32x4, r3)))
        let a3 = cast #bit(Simd.U64x2, Simd.interleaveHigh(cast #bit(Simd.U32x4, r2), cast #bit(Simd.U32x4, r3)))
        r0 = cast #bit(Simd.S32x4, Simd.interleaveLow(a0, a2))
        r1 = cast #bit(Simd.S32x4, Simd.interleaveHigh(a0, a2))
        r2 = cast #bit(Simd.S32x4, Simd.interleaveLow(a1, a3))
        r3 = cast #bit(Simd.S32x4, Simd.interleaveHigh(a1, a3))
    }
}

// Adds a block whose only coefficient is its DC.
func addDeepDc(destination: [..] u16, stride: u64, width, height: u64, dc, maximum: s32)
{
    let value = (dc + 32) >> 6
    for row in height
    {
        let line = row * stride
        for column in width
        {
            destination[line + column] = clampSample!{u16}(cast(s32, destination[line + column]) + value, maximum)
        }
    }
}

// Adds an inverse 8x8 transform, section 8.5.13.
func addDeepIdct8x8(destination: [..] u16, stride: u64, block: [..] const s32, maximum: s32)
{
    // The first pass takes four rows at a time and leaves them as rows; the second one takes
    // four columns at a time.
    var work: [64] s32
    for half in 2_u64
    {
        let source = half * 4
        var r0     = Core.Slice.loadAt!{Simd.S32x4}(block, source)
        var r1     = Core.Slice.loadAt!{Simd.S32x4}(block, source + 8)
        var r2     = Core.Slice.loadAt!{Simd.S32x4}(block, source + 16)
        var r3     = Core.Slice.loadAt!{Simd.S32x4}(block, source + 24)
        var r4     = Core.Slice.loadAt!{Simd.S32x4}(block, source + 32)
        var r5     = Core.Slice.loadAt!{Simd.S32x4}(block, source + 40)
        var r6     = Core.Slice.loadAt!{Simd.S32x4}(block, source + 48)
        var r7     = Core.Slice.loadAt!{Simd.S32x4}(block, source + 56)
        idct8Lanes()
        let rows = half * 32
        storeDeepTransposed(work, rows, r0, r1, r2, r3)
        storeDeepTransposed(work, rows + 4, r4, r5, r6, r7)
    }

    for half in 2_u64
    {
        let source = half * 4
        var r0     = Core.Slice.loadAt!{Simd.S32x4}(work, source)
        var r1     = Core.Slice.loadAt!{Simd.S32x4}(work, source + 8)
        var r2     = Core.Slice.loadAt!{Simd.S32x4}(work, source + 16)
        var r3     = Core.Slice.loadAt!{Simd.S32x4}(work, source + 24)
        var r4     = Core.Slice.loadAt!{Simd.S32x4}(work, source + 32)
        var r5     = Core.Slice.loadAt!{Simd.S32x4}(work, source + 40)
        var r6     = Core.Slice.loadAt!{Simd.S32x4}(work, source + 48)
        var r7     = Core.Slice.loadAt!{Simd.S32x4}(work, source + 56)
        idct8Lanes()
        let output = half * 4
        addDeepRow4(destination, output, r0, maximum)
        addDeepRow4(destination, output + stride, r1, maximum)
        addDeepRow4(destination, output + 2 * stride, r2, maximum)
        addDeepRow4(destination, output + 3 * stride, r3, maximum)
        addDeepRow4(destination, output + 4 * stride, r4, maximum)
        addDeepRow4(destination, output + 5 * stride, r5, maximum)
        addDeepRow4(destination, output + 6 * stride, r6, maximum)
        addDeepRow4(destination, output + 7 * stride, r7, maximum)
    }
}

// Stores four columns as rows of a block eight values wide.
#[Swag.Inline]
private func storeDeepTransposed(output: [..] s32, offset: u64, c0, c1, c2, c3: Simd.S32x4)
{
    var r0 = c0
    var r1 = c1
    var r2 = c2
    var r3 = c3
    transposeDeep4()
    Core.Slice.storeAt(output, offset, r0)
    Core.Slice.storeAt(output, offset + 8, r1)
    Core.Slice.storeAt(output, offset + 16, r2)
    Core.Slice.storeAt(output, offset + 24, r3)
}

// Inverse 4x4 Hadamard transform of the intra 16x16 DC levels, section 8.5.10.
func hadamardDeep4x4(block: [..] s32)
{
    var r0 = Core.Slice.loadAt!{Simd.S32x4}(block)
    var r1 = Core.Slice.loadAt!{Simd.S32x4}(block, 4)
    var r2 = Core.Slice.loadAt!{Simd.S32x4}(block, 8)
    var r3 = Core.Slice.loadAt!{Simd.S32x4}(block, 12)
    for _ in 2
    {
        let e0 = r0 + r2
        let e1 = r0 - r2
        let e2 = r1 - r3
        let e3 = r1 + r3
        r0 = e0 + e3
        r1 = e1 + e2
        r2 = e1 - e2
        r3 = e0 - e3
        transposeDeep4()
    }

    Core.Slice.storeAt(block, 0, r0)
    Core.Slice.storeAt(block, 4, r1)
    Core.Slice.storeAt(block, 8, r2)
    Core.Slice.storeAt(block, 12, r3)
}

// The samples around an intra block of up to eight samples a side, from the lowest one on its left
// through its corner to the last one above its right neighbor.
private struct DeepEdge
{
    line: [32] s32
}

// Predicts one 4x4 block, section 8.3.1.2.
func predictDeep4x4(mode: u32, area: [..] u16, stride: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool, bitDepth: u32)
{
    var edge: DeepEdge
    readDeepEdge(ref edge, area, stride, 4, hasLeft, hasTop, hasTopLeft, hasTopRight, bitDepth)
    predictDeepSquare!{4}(mode, area, stride, ref edge, hasLeft, hasTop, bitDepth)
}

// Predicts one 8x8 block, section 8.3.2.2, from its filtered neighbors.
func predictDeep8x8(mode: u32, area: [..] u16, stride: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool, bitDepth: u32)
{
    var raw: DeepEdge
    readDeepEdge(ref raw, area, stride, 8, hasLeft, hasTop, hasTopLeft, hasTopRight, bitDepth)

    // Section 8.3.2.2.1. A sample whose neighbor is missing counts for it.
    var edge: DeepEdge
    let input = raw.line
    for index in 25_u64
    {
        let here   = input[index]
        var before = index == 0 ? here : input[index - 1]
        var after  = index == 24 ? here : input[index + 1]
        if (index == 9 and not hasTopLeft) or (index == 8 and not hasLeft)
        {
            before = here
        }

        if (index == 7 and not hasTopLeft) or (index == 8 and not hasTop)
        {
            after = here
        }

        edge.line[index] = (before + 2 * here + after + 2) >> 2
    }

    predictDeepSquare!{8}(mode, area, stride, ref edge, hasLeft, hasTop, bitDepth)
}

private func readDeepEdge(edge: *DeepEdge, area: [..] const u16, stride, size: u64, hasLeft, hasTop, hasTopLeft, hasTopRight: bool, bitDepth: u32)
{
    let middle = 1_s32 << (bitDepth - 1)
    for index in size
    {
        edge.line[size - 1 - index] = hasLeft ? cast(s32, area[(index + 1) * stride]) : middle
        edge.line[size + 1 + index] = hasTop ? cast(s32, area[1 + index]) : middle
    }

    edge.line[size] = hasTopLeft ? cast(s32, area[0]) : middle
    for index in size
    {
        edge.line[2 * size + 1 + index] = hasTopRight ? cast(s32, area[1 + size + index]) : edge.line[2 * size]
    }
}

private func predictDeepSquare!{Size: u64}(mode: u32, area: [..] u16, stride: u64, edge: *const DeepEdge, hasLeft, hasTop: bool, bitDepth: u32)
{
    // Both edges are addressed from the corner: the row above goes up from it, the left column down.
    const Corner = Size
    let line = edge.line
    var values: [Size, Size] s32
    if mode == IntraDc
    {
        var sum: s32
        for index in Size
        {
            sum += (hasLeft ? line[index] : 0) + (hasTop ? line[Corner + 1 + index] : 0)
        }

        let count = cast(s32, Size) * ((hasLeft ? 1 : 0) + (hasTop ? 1 : 0))
        fillDeep(area[stride + 1 until], stride, Size, Size, count ? (sum + count / 2) / count : 1_s32 << (bitDepth - 1))
        return
    }

    for y in Size
    {
        for x in Size
        {
            // Where the mode reads the line, and whether it averages two samples there or filters
            // three around them.
            var at:   u64
            var pair: bool
            switch mode
            {
            case IntraVertical:
                values[y, x] = line[Corner + 1 + x]
                continue

            case IntraHorizontal:
                values[y, x] = line[Corner - 1 - y]
                continue

            case IntraDownLeft:
                at = Corner + 2 + x + y

            case IntraDownRight:
                at = Corner + x - y

            case IntraVerticalRight:
                if 2 * x + 1 >= y
                {
                    at   = Corner + x - (y >> 1)
                    pair = not (y & 1)
                }
                else
                {
                    at = Corner + 1 + 2 * x - y
                }

            case IntraHorizontalDown:
                if 2 * y + 1 >= x
                {
                    at   = Corner + (x >> 1) - y
                    pair = not (x & 1)
                    at   -= pair ? 1 : 0
                }
                else
                {
                    at = Corner + x - 1 - 2 * y
                }

            case IntraVerticalLeft:
                at   = Corner + 1 + x + (y >> 1)
                pair = not (y & 1)
                at   += pair ? 0 : 1

            case IntraHorizontalUp:

                // Past the last sample on the left the mode repeats it.
                let first = y + (x >> 1)
                let s0    = line[Corner - 1 - min(first, Size - 1)]
                let s1    = line[Corner - 1 - min(first + 1, Size - 1)]
                let s2    = line[Corner - 1 - min(first + 2, Size - 1)]
                values[y, x] = x & 1 ? (s0 + 2 * s1 + s2 + 2) >> 2 : (s0 + s1 + 1) >> 1
                continue

            default:
                return
            }

            // The last sample above the right neighbor repeats too.
            let next = line[min(at + 1, 3 * Size)]
            values[y, x] = pair ? (line[at] + next + 1) >> 1 : (line[at - 1] + 2 * line[at] + next + 2) >> 2
        }
    }

    for y in Size
    {
        for x in Size
        {
            area[(y + 1) * stride + 1 + x] = cast(u16, values[y, x])
        }
    }
}

// Predicts one 16x16 block, section 8.3.3.
func predictDeep16x16(mode: u32, area: [..] u16, stride: u64, hasLeft, hasTop: bool, bitDepth: u32)
{
    switch mode
    {
    case Intra16Vertical:
        copyDeepAbove(area, stride, 16, 16)

    case Intra16Horizontal:
        copyDeepLeft(area, stride, 16, 16)

    case Intra16Dc:
        let sum   = (hasTop ? sumDeep(area, 1, 1, 16) : 0) + (hasLeft ? sumDeep(area, stride, stride, 16) : 0)
        var value = 1_s32 << (bitDepth - 1)
        if hasLeft and hasTop
        {
            value = (sum + 16) >> 5
        }
        else if hasLeft or hasTop
        {
            value = (sum + 8) >> 4
        }

        fillDeep(area[stride + 1 until], stride, 16, 16, value)

    case Intra16Plane:
        let h = (5 * slopeDeep(area, 1, 1, 8) + 32) >> 6
        let v = (5 * slopeDeep(area, stride, stride, 8) + 32) >> 6
        fillDeepPlane(area, stride, 16, 16, h, v, bitDepth)
    }
}

// Predicts one colour block of a subsampled picture, section 8.3.4: 8x8, or 8x16 in 4:2:2.
func predictDeepChroma(mode: u32, area: [..] u16, stride, height: u64, hasLeft, hasTop: bool, bitDepth: u32)
{
    switch mode
    {
    case IntraChromaDc:
        for band in height / 4
        {
            for side in 2_u64
            {
                // The blocks along the top edge but the first one, and the ones along the left
                // edge, prefer the edge they touch; the others average both.
                var useTop  = hasTop
                var useLeft = hasLeft
                if hasTop and hasLeft and (band == 0) != (side == 0)
                {
                    useTop  = band == 0
                    useLeft = band != 0
                }

                let sum   = (useTop ? sumDeep(area, 1 + side * 4, 1, 4) : 0) + (useLeft ? sumDeep(area, (band * 4 + 1) * stride, stride, 4) : 0)
                var value = 1_s32 << (bitDepth - 1)
                if useTop and useLeft
                {
                    value = (sum + 4) >> 3
                }
                else if useTop or useLeft
                {
                    value = (sum + 2) >> 2
                }

                fillDeep(area[(band * 4 + 1) * stride + 1 + side * 4 until], stride, 4, 4, value)
            }
        }

    case IntraChromaHorizontal:
        copyDeepLeft(area, stride, 8, height)

    case IntraChromaVertical:
        copyDeepAbove(area, stride, 8, height)

    case IntraChromaPlane:
        let rowSlope = slopeDeep(area, stride, stride, height / 2)
        let h        = (17 * slopeDeep(area, 1, 1, 4) + 16) >> 5
        let v        = height == 16 ? (5 * rowSlope + 32) >> 6 : (17 * rowSlope + 16) >> 5
        fillDeepPlane(area, stride, 8, height, h, v, bitDepth)
    }
}

private func sumDeep(samples: [..] const u16, start, step, count: u64)->s32
{
    var result: s32
    for index in count
    {
        result += samples[start + index * step]
    }

    return result
}

// The weighted difference between the two halves of the edge that starts at `start`. The sample one
// `step` before it is the corner both edges share.
private func slopeDeep(samples: [..] const u16, start, step, half: u64)->s32
{
    var result: s32
    for distance in 1_u64 to half
    {
        let low = start + (half - 1) * step - distance * step
        result += cast(s32, distance) * (cast(s32, samples[start + (half - 1 + distance) * step]) - cast(s32, samples[low]))
    }

    return result
}

// Fills a block with a plane through its two far corners, sections 8.3.3.4 and 8.3.4.4.
private func fillDeepPlane(area: [..] u16, stride, width, height: u64, h, v: s32, bitDepth: u32)
{
    let maximum = maximumSample!{u16}(bitDepth)
    let corners = cast(s32, area[height * stride]) + cast(s32, area[width])
    let first   = 16 * (corners + 1) - (cast(s32, width / 2) - 1) * h - (cast(s32, height / 2) - 1) * v
    for y in height
    {
        for x in width
        {
            area[(y + 1) * stride + 1 + x] = clampSample!{u16}((first + h * cast(s32, x) + v * cast(s32, y)) >> 5, maximum)
        }
    }
}

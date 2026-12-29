#global #[Swag.StrictSafety]
#global namespace Vp9
#global internal

using Core

func predictIntraDc!{T}(dst: [..] T, stride: u64, width, height: u32, above, left: [..] const T, bitDepth: u32)
{
    Swag.assert((not above.count or above.count == width) and (not left.count or left.count == height))
    let count = cast(u32, above.count + left.count)
    var sum: u32
    for pixel in above
    {
        sum += pixel
    }

    for pixel in left
    {
        sum += pixel
    }

    // The top-left block has no reconstructed edges and uses the half-range sample.
    let dc = cast(T, count ? (sum + count / 2) / count : 1_u32 << (bitDepth - 1))
    for row in height
    {
        fillSamples!{T}(dst[row * stride until dst.count], dc, width)
    }
}

#[Swag.Inline]
private func interpolate2!{T}(a, b: T)->T
{
    return cast(T, (cast(u32, a) + b + 1) >> 1)
}

#[Swag.Inline]
private func interpolate3!{T}(a, b, c: T)->T
{
    return cast(T, (cast(u32, a) + 2 * cast(u32, b) + c + 2) >> 2)
}

private func predictIntraSample!{T, Size: u32}(mode: IntraMode, edge: *const ([3 * Size + 1] T), x, y, maximum: s32)->T
{
    // The corner sits between the reversed left edge and the top edge.
    let last = cast(s32, Size) - 1
    let top  = (deref edge)[Size + 1 until 3 * Size + 1]
    let left = (deref edge)[0 until Size]
    switch mode
    {
    case .TrueMotion:
        return cast(T, Math.clamp(cast(s32, top[x]) + left[last - y] - (deref edge)[Size], 0, maximum))

    case .D45:
        let at = x + y
        return at == 2 * last ? top[2 * last + 1] : interpolate3(top[at], top[at + 1], top[at + 2])

    case .D63:
        let at = x + y / 2
        return y & 1 ? interpolate3(top[at], top[at + 1], top[at + 2]) : interpolate2(top[at], top[at + 1])

    case .D207:
        let at = y + x / 2
        let b  = left[last - Math.min(last, at + 1)]
        let a  = left[last - Math.min(last, at)]
        return x & 1 ? interpolate3(a, b, left[last - Math.min(last, at + 2)]) : interpolate2(a, b)

    case .D135:
        let at = cast(s32, Size) + x - y
        return interpolate3((deref edge)[at - 1], (deref edge)[at], (deref edge)[at + 1])

    case .D117, .D153:
        let along    = mode == .D117 ? x : y
        let down     = mode == .D117 ? y : x
        let step     = mode == .D117 ? 1_s32 : -1_s32
        let diagonal = Size == 4 ? (along ? down / 2 : 0_s32) : Math.min(along, down / 2)
        let row      = down - 2 * diagonal
        let at       = cast(s32, Size) + step * (row >= 2 ? 1 - row : along - diagonal)
        return row ? interpolate3((deref edge)[at - step], (deref edge)[at], (deref edge)[at + step]) : interpolate2((deref edge)[at], (deref edge)[at + step])

    default:
        unreachable
    }
}

// Predicts the square whose first sample is `plane[at]`, from the samples above it and on its left.
func predictIntraSquare!{T, Size: u32}(plane: [..] T, at: u64, stride, availableWidth, availableHeight: u32, mode: IntraMode, hasAbove, hasLeft, hasRight: bool, bitDepth: u32)
{
    #static if T == u8
    {
        if mode == .Dc and hasAbove and hasLeft and availableWidth >= Size and availableHeight >= Size
        {
            let source = plane[at - stride until plane.count]
            var sum: u32
            #static if Size == 4
            {
                let pixels: Math.Simd.U32x4 = [Slice.loadAt!{u32}(source), 0, 0, 0]
                sum = Math.Simd.sumWide(cast #bit(Math.Simd.U8x16, pixels))
            }
            else if Size == 8
            {
                let pixels: Math.Simd.U64x2 = [Slice.loadAt!{u64}(source), 0]
                sum = Math.Simd.sumWide(cast #bit(Math.Simd.U8x16, pixels))
            }
            else if Size == 16
            {
                sum = Math.Simd.sumWide(Slice.loadAt!{Math.Simd.U8x16}(source))
            }
            else
            {
                sum = Math.Simd.sumWide(Slice.loadAt!{Math.Simd.U8x16}(source)) + Math.Simd.sumWide(Slice.loadAt!{Math.Simd.U8x16}(source, 16))
            }

            for row in Size
            {
                sum += plane[at + cast(u64, row) * stride - 1]
            }

            let dc = cast(u8, (sum + Size) / (Size * 2))
            for row in Size
            {
                Slice.fill(plane[at + cast(u64, row) * stride until at + cast(u64, row) * stride + Size], dc)
            }

            return
        }
    }

    // Missing edges use values around the middle of the range.
    let middle = 1_u32 << (T == u8 ? 7_u32 : bitDepth - 1)
    var edge: [3 * Size + 1] T
    if hasAbove
    {
        let width = Size == 4 ? (hasRight ? 8_u32 : 4_u32) : Math.min(availableWidth, Size)
        Slice.copy(edge[Size + 1 until Size + 1 + width], plane[at - stride until at - stride + width])
        if width < Size * 2
        {
            fillSamples!{T}(edge[Size + 1 + width until 3 * Size + 1], edge[Size + width], Size * 2 - width)
        }
    }
    else
    {
        fillSamples!{T}(edge[Size + 1 until 3 * Size + 1], cast(T, middle - 1), Size * 2)
    }

    for y in cast(s32, Size)
    {
        let availableY = Size == 4 ? cast(u64, y) : Math.min(cast(u64, y), availableHeight - 1)
        edge[Size - 1 - cast(u32, y)] = hasLeft ? plane[at + availableY * stride - 1] : cast(T, middle + 1)
    }

    if mode == .Dc
    {
        let top      = edge[Size + 1 until Size + 1 + (hasAbove ? Size : 0_u32)]
        let leftEdge = edge[0 until hasLeft ? Size : 0_u32]
        predictIntraDc!{T}(plane[at until plane.count], stride, Size, Size, top, leftEdge, bitDepth)
        return
    }

    if mode == .Horizontal or mode == .Vertical
    {
        for y in cast(s32, Size)
        {
            let row = plane[at + cast(u64, y) * stride until plane.count]
            if mode == .Horizontal
            {
                fillSamples!{T}(row, edge[Size - 1 - cast(u32, y)], Size)
            }
            else
            {
                Slice.copy(row[until Size], edge[Size + 1 until 2 * Size + 1])
            }
        }

        return
    }

    let maximum = maximumSample!{T}(bitDepth)
    edge[Size] = hasAbove ? (hasLeft ? plane[at - stride - 1] : cast(T, middle + 1)) : cast(T, middle - 1)
    for y in cast(s32, Size)
    {
        for x in cast(s32, Size)
        {
            plane[at + cast(u64, y) * stride + cast(u64, x)] = predictIntraSample!{T, Size}(mode, ref edge, x, y, maximum)
        }
    }
}

#global namespace Vp9
#global internal

using Core

func predictIntraDc8(dst: [*] u8, stride: u64, width, height: u32, above, left: [..] const u8)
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
    let dc = count ? cast(u8, (sum + count / 2) / count) : 128_u8
    for row in height
    {
        Memory.set(dst + row * stride, dc, width)
    }
}

#[Swag.Inline]
private func interpolate2(a, b: u8)->u8
{
    return cast(u8, (cast(u32, a) + b + 1) >> 1)
}

#[Swag.Inline]
private func interpolate3(a, b, c: u8)->u8
{
    return cast(u8, (cast(u32, a) + 2 * cast(u32, b) + c + 2) >> 2)
}

private func predictIntraSample!{Size: u32}(mode: IntraMode, edge: [*] const u8, x, y: s32)->u8
{
    // The corner sits between the reversed left edge and the top edge.
    let last = cast(s32, Size) - 1
    let top  = edge + (Size + 1)
    let left = edge + last
    switch mode
    {
    case .TrueMotion:
        return cast(u8, Math.clamp(cast(s32, top[x]) + left[-y] - edge[Size], 0, 255))

    case .D45:
        let at = x + y
        return at == 2 * last ? top[2 * last + 1] : interpolate3(top[at], top[at + 1], top[at + 2])

    case .D63:
        let at = x + y / 2
        return y & 1 ? interpolate3(top[at], top[at + 1], top[at + 2]) : interpolate2(top[at], top[at + 1])

    case .D207:
        let at = y + x / 2
        let b  = left[-Math.min(last, at + 1)]
        let a  = left[-Math.min(last, at)]
        return x & 1 ? interpolate3(a, b, left[-Math.min(last, at + 2)]) : interpolate2(a, b)

    case .D135:
        let at = cast(s32, Size) + x - y
        return interpolate3(edge[at - 1], edge[at], edge[at + 1])

    case .D117, .D153:
        let along    = mode == .D117 ? x : y
        let down     = mode == .D117 ? y : x
        let step     = mode == .D117 ? 1_s32 : -1_s32
        let diagonal = Size == 4 ? (along ? down / 2 : 0_s32) : Math.min(along, down / 2)
        let row      = down - 2 * diagonal
        let at       = cast(s32, Size) + step * (row >= 2 ? 1 - row : along - diagonal)
        return row ? interpolate3(edge[at - step], edge[at], edge[at + step]) : interpolate2(edge[at], edge[at + step])

    default:
        unreachable
    }
}

func predictIntraSquare!{Size: u32}(dst: [*] u8, stride, availableWidth, availableHeight: u32, mode: IntraMode, hasAbove, hasLeft, hasRight: bool)
{
    if mode == .Dc and hasAbove and hasLeft and availableWidth >= Size and availableHeight >= Size
    {
        let source = dst - stride
        var sum: u32
        #static if Size == 4
        {
            let pixels: Math.Simd.U32x4 = [cast([*] const u32, source)[0], 0, 0, 0]
            sum = Math.Simd.sumWide(cast #bit(Math.Simd.U8x16, pixels))
        }
        else if Size == 8
        {
            let pixels: Math.Simd.U64x2 = [cast([*] const u64, source)[0], 0]
            sum = Math.Simd.sumWide(cast #bit(Math.Simd.U8x16, pixels))
        }
        else if Size == 16
        {
            sum = Math.Simd.sumWide(Math.Simd.load(source))
        }
        else
        {
            sum = Math.Simd.sumWide(Math.Simd.load(source)) + Math.Simd.sumWide(Math.Simd.load(source + 16))
        }

        for row in Size
        {
            sum += (dst + cast(u64, row) * stride - 1)[0]
        }

        let dc = cast(u8, (sum + Size) / (Size * 2))
        for row in Size
        {
            Memory.set(dst + cast(u64, row) * stride, dc, Size)
        }

        return
    }

    var edge: [3 * Size + 1] u8
    let above = edge.buffer + (Size + 1)
    let left  = edge.buffer + (Size - 1)
    if hasAbove
    {
        let width = Size == 4 ? (hasRight ? 8_u32 : 4_u32) : Math.min(availableWidth, Size)
        Memory.copy(above, dst - stride, width)
        if width < Size * 2
        {
            Memory.set(above + width, above[width - 1], Size * 2 - width)
        }
    }
    else
    {
        Memory.set(above, 127, Size * 2)
    }

    for y in cast(s32, Size)
    {
        let availableY = Size == 4 ? cast(u64, y) : Math.min(cast(u64, y), availableHeight - 1)
        left[-y] = hasLeft ? (dst + availableY * stride - 1)[0] : 129_u8
    }

    if mode == .Dc
    {
        let top      = Swag.makeSlice(cast([*] const u8, above), hasAbove ? cast(u64, Size) : 0_u64)
        let leftEdge = Swag.makeSlice(cast([*] const u8, edge.buffer), hasLeft ? cast(u64, Size) : 0_u64)
        predictIntraDc8(dst, stride, Size, Size, top, leftEdge)
        return
    }

    if mode == .Horizontal or mode == .Vertical
    {
        for y in cast(s32, Size)
        {
            let row = dst + cast(u64, y) * stride
            if mode == .Horizontal
            {
                Memory.set(row, left[-y], Size)
            }
            else
            {
                Memory.copy(row, above, Size)
            }
        }

        return
    }

    edge[Size] = hasAbove ? (hasLeft ? (dst - stride - 1)[0] : 129_u8) : 127_u8
    for y in cast(s32, Size)
    {
        for x in cast(s32, Size)
        {
            dst[cast(u64, y) * stride + cast(u64, x)] = predictIntraSample!{Size}(mode, edge.buffer, x, y)
        }
    }
}

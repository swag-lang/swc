#global namespace Vp9
#global internal

using Core

func predictIntraDc8(dst: [*] u8, stride: u64, width, height: u32, above, left: const [..] u8)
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

private func predictIntraSample4(mode: IntraMode, edge: const [*] u8, x, y: s32)->u8
{
    // The corner sits between the reversed left edge and the top edge.
    let top  = edge + 5
    let left = edge + 3
    switch mode
    {
    case .TrueMotion:
        return cast(u8, Math.clamp(cast(s32, top[x]) + left[-y] - edge[4], 0, 255))

    case .D45:
        let at = x + y
        return at == 6 ? top[7] : interpolate3(top[at], top[at + 1], top[at + 2])

    case .D63:
        let at = x + y / 2
        return y & 1 ? interpolate3(top[at], top[at + 1], top[at + 2]) : interpolate2(top[at], top[at + 1])

    case .D207:
        let at = y + x / 2
        let b  = left[-Math.min(3, at + 1)]
        let a  = left[-Math.min(3, at)]
        return x & 1 ? interpolate3(a, b, left[-Math.min(3, at + 2)]) : interpolate2(a, b)

    case .D135:
        let at = 4 + x - y
        return interpolate3(edge[at - 1], edge[at], edge[at + 1])

    case .D117, .D153:
        let along = mode == .D117 ? x : y
        let down  = mode == .D117 ? y : x
        let step  = mode == .D117 ? 1_s32 : -1_s32
        let at    = 4 + step * (not along and down >= 2 ? 1 - down : along - down / 2)
        return (down & 1) or (not along and down >= 2) ? interpolate3(edge[at - step], edge[at], edge[at + step]) : interpolate2(edge[at], edge[at + step])

    default:
        return 0
    }
}

func predictIntra4(dst: [*] u8, stride: u32, mode: IntraMode, hasAbove, hasLeft, hasRight: bool)
{
    var edge: [13] u8
    let above = edge.buffer + 5
    let left  = edge.buffer + 3
    if hasAbove
    {
        Memory.copy(above, dst - stride, hasRight ? 8_u64 : 4_u64)
        if not hasRight
        {
            Memory.set(above + 4, above[3], 4)
        }
    }
    else
    {
        Memory.set(above, 127, 8)
    }

    for y in 4_s32
    {
        left[-y] = hasLeft ? (dst + cast(u64, y) * stride - 1)[0] : 129_u8
    }

    if mode == .Dc
    {
        let top      = Swag.makeSlice(cast(const [*] u8, above), hasAbove ? 4_u64 : 0_u64)
        let leftEdge = Swag.makeSlice(cast(const [*] u8, edge.buffer), hasLeft ? 4_u64 : 0_u64)
        predictIntraDc8(dst, stride, 4, 4, top, leftEdge)
        return
    }

    if mode == .Horizontal or mode == .Vertical
    {
        for y in 4_s32
        {
            let row = dst + cast(u64, y) * stride
            if mode == .Horizontal
            {
                Memory.set(row, left[-y], 4)
            }
            else
            {
                Memory.copy(row, above, 4)
            }
        }

        return
    }

    edge[4] = hasAbove ? (hasLeft ? (dst - stride - 1)[0] : 129_u8) : 127_u8
    for y in 4_s32
    {
        for x in 4_s32
        {
            dst[cast(u64, y) * stride + cast(u64, x)] = predictIntraSample4(mode, edge.buffer, x, y)
        }
    }
}

#global #[Swag.StrictSafety]
#global internal
#global namespace Shading

struct CookPush
{
    source:      ConstElements!{u32}
    destination: Elements!{u32}
    width:       u32
    height:      u32
}

private const CookWeights: [16] s32 = [0, 4, 9, 13, 17, 21, 26, 30, 34, 38, 43, 47, 51, 55, 60, 64]

private func squaredError(delta: S32x4)->s32 => delta.x * delta.x + delta.y * delta.y + delta.z * delta.z + delta.w * delta.w

// Returns an end of the line on seven bits and the bit that its lanes share: `parity`, or the closest one when it is negative.
private func quantizeEnd(value: S32x4, parity: s32)->S32x4
{
    let even = value & ~1
    let odd  = Swag.max(even - 1 + (value & 1) * 2, 1)
    if parity == 0
    {
        return even
    }

    if parity == 1
    {
        return odd
    }

    return squaredError(value - even) <= squaredError(value - odd) ? even : odd
}

// The words of a block, filled from the first bit.
private struct BlockWriter
{
    words:    [4] u32
    position: u32
}

private impl BlockWriter
{
    mtd put(value, count: u32)
    {
        let word  = .position / 32
        let shift = .position % 32
        .words[word] |= value << shift
        if shift + count > 32
        {
            .words[word + 1] |= value >> (32 - shift)
        }

        .position += count
    }
}

// Fits one BC7 block of mode 6 by invocation. The words that it reads are RGBA8, the bottom row first. The blocks that it writes
// are packed little endian, the top row first, and repeat the texels of the edge.
#[Swag.Shader.Compute(8, 8)]
func fitBlock(push: CookPush)
{
    let at          = Swag.Shader.globalInvocationId().xy
    let size: U32x2 = [push.width, push.height]
    let grid        = (size + 3) / 4
    if Swag.vecAny(at >= grid)
    {
        return
    }

    let pixels         = push.source.items()
    var texels:  [16] S32x4
    var minimum: S32x4 = [255, 255, 255, 255]
    var maximum: S32x4 = [0, 0, 0, 0]
    for i in 16_u32
    {
        let corner: U32x2 = [i % 4, i / 4]
        let point         = Swag.min(at * 4 + corner, size - 1)
        let pixel         = pixels[(push.height - 1 - point.y) * push.width + point.x]
        texels[i] = cast(S32x4, [cast(s32, pixel & 255), cast(s32, (pixel >> 8) & 255), cast(s32, (pixel >> 16) & 255), cast(s32, pixel >> 24)])
        minimum   = Swag.min(minimum, texels[i])
        maximum   = Swag.max(maximum, texels[i])
    }

    // Fit to the extreme texels along the channel that varies the most.
    let spread = maximum - minimum
    var axis   = 0_u32
    for channel in 1_u32 until 4
    {
        if spread[channel] > spread[axis]
        {
            axis = channel
        }
    }

    var low  = texels[0]
    var high = low
    for i in 1_u32 until 16
    {
        if texels[i][axis] < low[axis]
        {
            low = texels[i]
        }

        if texels[i][axis] > high[axis]
        {
            high = texels[i]
        }
    }

    let parity = minimum.w == 255 ? 1_s32 : maximum.w == 0 ? 0_s32 : -1_s32
    low  = quantizeEnd(low, parity)
    high = quantizeEnd(high, parity)

    var palette: [16] S32x4
    for i in 16_u32
    {
        let weight = CookWeights[i]
        palette[i] = (low * (64 - weight) + high * weight + 32) >> 6
    }

    var indices: [16] u32
    for i in 16_u32
    {
        var best = squaredError(texels[i] - palette[0])
        indices[i] = 0
        for entry in 1_u32 until 16
        {
            let error = squaredError(texels[i] - palette[entry])
            if error < best
            {
                best       = error
                indices[i] = entry
            }
        }
    }

    // The index of the first texel has no high bit. The line is turned around when it needs one.
    if indices[0] >= 8
    {
        let first = low
        low  = high
        high = first
        for i in 16_u32
        {
            indices[i] = 15 - indices[i]
        }
    }

    var block = BlockWriter{words: [64, 0, 0, 0], position: 7}
    for channel in 4_u32
    {
        block.put(cast(u32, low[channel] >> 1), 7)
        block.put(cast(u32, high[channel] >> 1), 7)
    }

    block.put(cast(u32, low.x & 1), 1)
    block.put(cast(u32, high.x & 1), 1)
    block.put(indices[0], 3)
    for i in 1_u32 until 16
    {
        block.put(indices[i], 4)
    }

    let blocks = push.destination.items()
    let start  = (at.y * grid.x + at.x) * 4
    for i in 4_u32
    {
        blocks[start + i] = block.words[i]
    }
}

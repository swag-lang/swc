#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math, Core.Math.Simd

private struct PvrtcDecodePush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    width, height, textureWidth, textureHeight, blockWidth, opaque, topDown: u32
}

private func pvrtcBlockAt(push: PvrtcDecodePush, x, y: u32)->u32 =>
    pvrtcBlockIndex(x, y, push.textureWidth / push.blockWidth, push.textureHeight / 4) * 2

private func storedPvrtc2Weight(push: PvrtcDecodePush, x, y: u32)->u32
{
    let block = pvrtcBlockAt(push, x / 8, y / 4)
    let modulation = push.source[block]
    let special = (push.source[block + 1] & 1) != 0
    let row = y % 4
    let column = x % 8
    if not special
    {
        return ((modulation >> (row * 8 + column)) & 1) * 8
    }

    let stored = pvrtc2Modulation(modulation)
    let code = (stored.bits >> (2 * (row * 4 + column / 2))) & 3
    return pvrtcModulationWeight(code, false)
}

private func samplePvrtcWeight(push: PvrtcDecodePush, x, y: u32)->u32
{
    let block = pvrtcBlockAt(push, x / push.blockWidth, y / 4)
    let modulation = push.source[block]
    let special = (push.source[block + 1] & 1) != 0
    if push.blockWidth == 4
    {
        let selector = (modulation >> (2 * ((y % 4) * 4 + x % 4))) & 3
        return pvrtcModulationWeight(selector, special)
    }

    if not special or ((x ^ y) & 1) == 0
    {
        return storedPvrtc2Weight(push, x, y)
    }

    let fill = pvrtc2Modulation(modulation).fill
    var sides, vertical: u32
    if fill != .Vertical
    {
        sides = storedPvrtc2Weight(push, (x + push.textureWidth - 1) % push.textureWidth, y) +
                storedPvrtc2Weight(push, (x + 1) % push.textureWidth, y)
    }

    if fill != .Horizontal
    {
        vertical = storedPvrtc2Weight(push, x, (y + push.textureHeight - 1) % push.textureHeight) +
                   storedPvrtc2Weight(push, x, (y + 1) % push.textureHeight)
    }

    return pvrtcInterpolatedWeight(fill, sides, vertical)
}

// The two endpoint images are sampled around the centers of the stored blocks.
private func filterPvrtc(upperLeft, lowerLeft, upperRight, lowerRight, x, y, width: u32, second: bool)->U32x4
{
    let left  = pvrtcEndpoint(upperLeft, second) * (4 - y) + pvrtcEndpoint(lowerLeft, second) * y
    let right = pvrtcEndpoint(upperRight, second) * (4 - y) + pvrtcEndpoint(lowerRight, second) * y
    let value = left * (width - x) + right * x
    if width == 8
    {
        let rgb = (value >> 2) + (value >> 7)
        let alpha = (value[3] >> 1) + (value[3] >> 5)
        return cast(U32x4, [rgb[0], rgb[1], rgb[2], alpha])
    }

    let rgb = (value >> 1) + (value >> 6)
    return cast(U32x4, [rgb[0], rgb[1], rgb[2], value[3] + (value[3] >> 4)])
}

#[Swag.Shader.Compute(8, 8)]
private func decodePvrtcBlocks(push: PvrtcDecodePush)
{
    let tid = Swag.Shader.globalInvocationId()
    let x = tid[0]
    let row = tid[1]
    if x >= push.width or row >= push.height
    {
        return
    }

    let y = push.topDown != 0 ? push.height - row - 1 : row
    let modulation = samplePvrtcWeight(push, x, y)
    let weight = modulation & 15

    let left = (x + push.textureWidth - push.blockWidth / 2) % push.textureWidth
    let top = (y + push.textureHeight - 2) % push.textureHeight
    let column = left / push.blockWidth
    let line = top / 4
    let nextColumn = (column + 1) % (push.textureWidth / push.blockWidth)
    let nextLine = (line + 1) % (push.textureHeight / 4)
    let upperLeft  = push.source[pvrtcBlockAt(push, column, line) + 1]
    let lowerLeft  = push.source[pvrtcBlockAt(push, column, nextLine) + 1]
    let upperRight = push.source[pvrtcBlockAt(push, nextColumn, line) + 1]
    let lowerRight = push.source[pvrtcBlockAt(push, nextColumn, nextLine) + 1]
    let first  = filterPvrtc(upperLeft, lowerLeft, upperRight, lowerRight, left % push.blockWidth, top % 4, push.blockWidth, false)
    let second = filterPvrtc(upperLeft, lowerLeft, upperRight, lowerRight, left % push.blockWidth, top % 4, push.blockWidth, true)
    let rgba = (first * (8 - weight) + second * weight) >> 3

    let alpha = push.opaque != 0 ? 255_u32 : (modulation & PvrtcTransparent) != 0 ? 0_u32 : rgba[3]
    push.target[row * push.width + x] = rgba[0] | (rgba[1] << 8) | (rgba[2] << 16) | (alpha << 24)
}

func decodePvrtcGpu(compute: *Gpu.ComputeContext, source: [..] const u8, target: [..] u8,
                    width, height, blockWidth, opaque, topDown: u32) fail
    where waits
{
    let textureWidth = Math.max(width, blockWidth * 2)
    let textureHeight = Math.max(height, 8_u32)
    let bind = func|width, height, textureWidth, textureHeight, blockWidth, opaque, topDown|
                   (src: Gpu.Canvas.ConstElements!{u32}, dst: Gpu.Canvas.Elements!{u32})->PvrtcDecodePush
    {
        return {src, dst, width, height, textureWidth, textureHeight, blockWidth, opaque, topDown}
    }

    try compute.dispatchTransformBytes(Swag.Shader.of!{PvrtcDecodePush}(decodePvrtcBlocks),
                                       source, target, bind, width, height)
}

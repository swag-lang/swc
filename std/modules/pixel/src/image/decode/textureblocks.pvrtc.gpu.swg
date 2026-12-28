#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math, Core.Math.Simd

private struct Pvrtc4DecodePush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    width, height, textureWidth, textureHeight, opaque, topDown: u32
}

private func pvrtc4Block(push: Pvrtc4DecodePush, x, y: u32)->u32 =>
    pvrtcBlockIndex(x, y, push.textureWidth / 4, push.textureHeight / 4) * 2

// The two endpoint images are sampled around the centers of the stored blocks.
private func filterPvrtc4(upperLeft, lowerLeft, upperRight, lowerRight, x, y: u32, second: bool)->U32x4
{
    let left  = pvrtcEndpoint(upperLeft, second) * (4 - y) + pvrtcEndpoint(lowerLeft, second) * y
    let right = pvrtcEndpoint(upperRight, second) * (4 - y) + pvrtcEndpoint(lowerRight, second) * y
    let value = left * (4 - x) + right * x
    let rgb   = (value >> 1) + (value >> 6)
    return cast(U32x4, [rgb[0], rgb[1], rgb[2], value[3] + (value[3] >> 4)])
}

#[Swag.Shader.Compute(8, 8)]
private func decodePvrtc4Blocks(push: Pvrtc4DecodePush)
{
    let tid = Swag.Shader.globalInvocationId()
    let x = tid[0]
    let row = tid[1]
    if x >= push.width or row >= push.height
    {
        return
    }

    let y = push.topDown != 0 ? push.height - row - 1 : row
    let block = pvrtc4Block(push, x / 4, y / 4)
    let selectors = push.source[block]
    let special = (push.source[block + 1] & 1) != 0
    let selector = (selectors >> (2 * ((y % 4) * 4 + x % 4))) & 3
    let modulation = pvrtc4Weight(selector, special)
    let weight = modulation & 15

    let left = (x + push.textureWidth - 2) % push.textureWidth
    let top = (y + push.textureHeight - 2) % push.textureHeight
    let column = left / 4
    let line = top / 4
    let nextColumn = (column + 1) % (push.textureWidth / 4)
    let nextLine = (line + 1) % (push.textureHeight / 4)
    let upperLeft  = push.source[pvrtc4Block(push, column, line) + 1]
    let lowerLeft  = push.source[pvrtc4Block(push, column, nextLine) + 1]
    let upperRight = push.source[pvrtc4Block(push, nextColumn, line) + 1]
    let lowerRight = push.source[pvrtc4Block(push, nextColumn, nextLine) + 1]
    let first  = filterPvrtc4(upperLeft, lowerLeft, upperRight, lowerRight, left % 4, top % 4, false)
    let second = filterPvrtc4(upperLeft, lowerLeft, upperRight, lowerRight, left % 4, top % 4, true)
    let rgba = (first * (8 - weight) + second * weight) >> 3

    let alpha = push.opaque != 0 ? 255_u32 : (modulation & PvrtcTransparent) != 0 ? 0_u32 : rgba[3]
    push.target[row * push.width + x] = rgba[0] | (rgba[1] << 8) | (rgba[2] << 16) | (alpha << 24)
}

func decodePvrtc4Gpu(compute: *Gpu.ComputeContext, source: [..] const u8, target: [..] u8,
                     width, height, opaque, topDown: u32) fail
    where waits
{
    let textureWidth = Math.max(width, 8_u32)
    let textureHeight = Math.max(height, 8_u32)
    let bind = func|width, height, textureWidth, textureHeight, opaque, topDown|
                   (src: Gpu.Canvas.ConstElements!{u32}, dst: Gpu.Canvas.Elements!{u32})->Pvrtc4DecodePush
    {
        return {src, dst, width, height, textureWidth, textureHeight, opaque, topDown}
    }

    try compute.dispatchTransformBytes(Swag.Shader.of!{Pvrtc4DecodePush}(decodePvrtc4Blocks),
                                       source, target, bind, width, height)
}

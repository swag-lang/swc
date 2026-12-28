#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math, Core.Math.Simd

#[Swag.Shader.Compute(8, 8)]
func decodeBc7Blocks(push: RgbaBlockPush)
{
    let tid = Swag.Shader.globalInvocationId()
    if tid[0] >= push.columns or tid[1] >= push.rows
    {
        return
    }

    let at = (tid[1] * push.columns + tid[0]) * 4
    var bits = BlockWordBits{words: cast(U32x4, [push.source[at], push.source[at + 1],
                                              push.source[at + 2], push.source[at + 3]])}
    let prefix = bits.words[0] & 255
    var pixels: [16] u32
    if prefix != 0
    {
        decodeBc7Colors!{BlockWordBits}(ref bits, Math.trailingZeros(prefix), ref pixels)
    }
    else
    {
        clearBc7Block(ref pixels)
    }

    let x = tid[0] * 4
    let y = tid[1] * 4
    for row in Math.min(4_u32, push.height - y)
    {
        let sourceY = y + row
        let targetY = push.topDown != 0 ? push.height - sourceY - 1 : sourceY
        for column in Math.min(4_u32, push.width - x)
        {
            push.target[targetY * push.width + x + column] = pixels[row * 4 + column]
        }
    }
}

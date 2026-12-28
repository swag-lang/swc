#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math, Core.Math.Simd

private struct Bc7WordBits
{
    words: U32x4
    cursor: u32
}

internal impl Bc7WordBits
{
    mtd const bc7IndexStream()->Bc7WordBits => {.words, .cursor}

    mtd read(count: u32)->u32
    {
        let word = .cursor / 32
        let shift = .cursor % 32
        let mask = (1_u32 << count) - 1
        var value = .words[word] >> shift
        if shift + count > 32
        {
            value |= .words[word + 1] << (32 - shift)
        }

        .cursor += count
        return value & mask
    }
}

#[Swag.Shader.Compute(8, 8)]
func decodeBc7Blocks(push: RgbaBlockPush)
{
    let tid = Swag.Shader.globalInvocationId()
    if tid[0] >= push.columns or tid[1] >= push.rows
    {
        return
    }

    let at = (tid[1] * push.columns + tid[0]) * 4
    var bits = Bc7WordBits{words: cast(U32x4, [push.source[at], push.source[at + 1],
                                              push.source[at + 2], push.source[at + 3]])}
    let prefix = bits.words[0] & 255
    var pixels: [16] u32
    if prefix != 0
    {
        decodeBc7Colors!{Bc7WordBits}(ref bits, Math.trailingZeros(prefix), ref pixels)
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

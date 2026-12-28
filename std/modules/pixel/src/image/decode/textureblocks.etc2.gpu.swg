#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math, Core.Math.Simd

#[Swag.Shader.Compute(8, 8)]
func decodeEtcBlocks(push: RgbaBlockPush)
{
    let tid = Swag.Shader.globalInvocationId()
    if tid[0] >= push.columns or tid[1] >= push.rows
    {
        return
    }

    let at = (tid[1] * push.columns + tid[0]) * push.wordsPerBlock
    let hasAlpha = push.format == .ETC2RGBA
    let rgbAt = hasAlpha ? at + 2 : at
    let rgbWords = cast(U32x2, [push.source[rgbAt], push.source[rgbAt + 1]])
    var bytes: [8] u32
    for index in 8_u32
    {
        bytes[index] = (rgbWords[index / 4] >> ((index % 4) * 8)) & 255
    }

    let selectors = Swag.byteSwap(rgbWords[1])
    var pixels: [16] u32
    if push.format == .ETC2PunchThrough
    {
        decodeEtc2ColorBlock!{true}(bytes, selectors, ref pixels)
    }
    else
    {
        decodeEtc2ColorBlock!{false}(bytes, selectors, ref pixels)
    }

    var alphaSelectors: U32x2
    var alphaBase, alphaMultiplier: s32
    var alphaTable: u32
    if hasAlpha
    {
        let words = cast(U32x2, [push.source[at], push.source[at + 1]])
        let info = (words[0] >> 8) & 255
        alphaBase = cast(s32, words[0] & 255)
        alphaMultiplier = cast(s32, info >> 4)
        alphaTable = info & 15
        alphaSelectors = eacSelectorWords(words)
    }

    let x = tid[0] * 4
    let y = tid[1] * 4
    for row in Math.min(4_u32, push.height - y)
    {
        let sourceY = y + row
        let targetY = push.topDown != 0 ? push.height - sourceY - 1 : sourceY
        for column in Math.min(4_u32, push.width - x)
        {
            let at = row * 4 + column
            var pixel = pixels[at]
            if hasAlpha
            {
                let key = eacSelector(alphaSelectors, at)
                pixel = replaceEacAlpha(pixel, alphaBase, alphaMultiplier, alphaTable, key)
            }

            push.target[targetY * push.width + x + column] = pixel
        }
    }
}

#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math, Core.Math.Simd

private struct BlockSamplePush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    format: Format
    width, height, columns, gridWidth, wordsPerBlock, topDown: u32
}

// The signed BC and EAC ratios are zero or normal binary16 values. Their odd denominators
// are small enough that float32 rounding cannot cross or reach a binary16 midpoint.
func normalizedSampleHalfBits(numerator: s32, denominator: u32)->u32
{
    if numerator == 0
    {
        return 0
    }

    var magnitude = cast(u32, numerator < 0 ? -numerator : numerator)
    var exponent = 15_u32
    while magnitude < denominator
    {
        magnitude <<= 1
        exponent -= 1
    }

    let significand = ((magnitude << 10) + denominator / 2) / denominator
    let sign = numerator < 0 ? 0x8000_u32 : 0_u32
    return sign | (((exponent - 1) << 10) + significand)
}

private func signedBcSample(words: U32x2, pixel: u32)->u32
{
    let firstCode  = signedBlockByte(words[0] & 255)
    let secondCode = signedBlockByte((words[0] >> 8) & 255)
    let first  = Math.max(firstCode, -127_s32)
    let second = Math.max(secondCode, -127_s32)
    let index  = bcBlockBits(words, 16 + pixel * 3, 7)
    if index < 2
    {
        return normalizedSampleHalfBits(index == 0 ? first : second, 127)
    }

    // The original codes choose the mode, even when both clamp to -127.
    let steps = firstCode > secondCode ? 7_s32 : 5_s32
    if steps == 5 and index >= 6
    {
        return index == 6 ? 0xBC00_u32 : 0x3C00_u32
    }

    let weight = cast(s32, index - 1)
    return normalizedSampleHalfBits(first * (steps - weight) + second * weight, cast(u32, 127 * steps))
}

func eacSelectorWords(words: U32x2)->U32x2 =>
    cast(U32x2, [Swag.byteSwap(words[1]), Swag.byteSwap(words[0])])

// EAC selectors are big-endian and run down each column.
func eacSelector(selectors: U32x2, pixel: u32)->u32
{
    let columnOrder = (pixel % 4) * 4 + pixel / 4
    return bcBlockBits(selectors, 45 - 3 * columnOrder, 7)
}

private func blockSample(words: U32x2, pixel: u32, format: Format)->u32
{
    if format == .BC4Signed or format == .BC5Signed
    {
        return signedBcSample(words, pixel)
    }

    let index = eacSelector(eacSelectorWords(words), pixel)
    let info = (words[0] >> 8) & 255
    let signed = format == .EacR11Signed or format == .EacRg11Signed
    let base = eacSampleBase(words[0] & 255, signed)
    let value = base + EacModifiers[info & 15, index] * eacSampleScale(info)
    return signed ? normalizedSampleHalfBits(Math.clamp(value, -1023, 1023), 1023) : eacUnorm16(value)
}

private func blockSamplePixel(push: BlockSamplePush, pixel: u32)->U32x2
{
    let x = pixel % push.width
    let row = pixel / push.width
    let y = push.topDown != 0 ? push.height - row - 1 : row
    let block = (y / 4 * push.columns + x / 4) * push.wordsPerBlock
    let lane = y % 4 * 4 + x % 4

    let red = blockSample(cast(U32x2, [push.source[block], push.source[block + 1]]), lane, push.format)
    var green: u32
    if push.wordsPerBlock == 4
    {
        green = blockSample(cast(U32x2, [push.source[block + 2], push.source[block + 3]]), lane, push.format)
    }

    return cast(U32x2, [red, green])
}

#[Swag.Shader.Compute(8, 8)]
private func decodeBlockSamples(push: BlockSamplePush)
{
    let tid = Swag.Shader.globalInvocationId()
    let pair = tid[1] * push.gridWidth + tid[0]
    let pixel = pair * 2
    let count = push.width * push.height
    if tid[0] >= push.gridWidth or pixel >= count
    {
        return
    }

    // Two pixels own whole u32 words, including when a pair crosses a row boundary.
    let first = blockSamplePixel(push, pixel)
    var second: U32x2
    if pixel + 1 < count
    {
        second = blockSamplePixel(push, pixel + 1)
    }

    if push.wordsPerBlock == 2
    {
        push.target[pair] = first[0] | (second[0] << 16)
    }
    else
    {
        let word = pair * 3
        push.target[word] = first[0] | (first[1] << 16)
        push.target[word + 1] = second[0] << 16
        if pixel + 1 < count
        {
            push.target[word + 2] = second[1]
        }
    }
}

func decodeBlockSamplesGpu(compute: *Gpu.ComputeContext, source: [..] const u8, target: [..] u8, format: Format,
                           width, height, wordsPerBlock, topDown: u32) fail
    where waits
{
    let columns = (width + 3) / 4
    let pairs = (width * height + 1) / 2
    let gridWidth = Math.min(pairs, 4096_u32)
    let gridHeight = (pairs + gridWidth - 1) / gridWidth
    let bind = func|format, width, height, columns, gridWidth, wordsPerBlock, topDown|
                   (src: Gpu.Canvas.ConstElements!{u32}, dst: Gpu.Canvas.Elements!{u32})->BlockSamplePush
    {
        return {src, dst, format, width, height, columns, gridWidth, wordsPerBlock, topDown}
    }

    if target.count % 4 == 0
    {
        try compute.dispatchTransformBytes(Swag.Shader.of!{BlockSamplePush}(decodeBlockSamples),
                                           source, target, bind, gridWidth, gridHeight)
    }
    else
    {
        var padded: Array!{u8}
        padded.resize(target.count + 2)
        try compute.dispatchTransformBytes(Swag.Shader.of!{BlockSamplePush}(decodeBlockSamples),
                                           source, padded.toSlice(), bind, gridWidth, gridHeight)
        Slice.copy(target, padded.toSlice()[until target.count])
    }
}

#global #[Swag.StrictSafety]
#global namespace TextureBlocks

using Core, Core.Math, Core.Math.Simd

struct Bc6hDecodePush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    width, height, paddedWidth, columns, rows, signed, topDown: u32
}

#[Swag.Shader.Compute(8, 8)]
private func decodeBc6hBlocks(push: Bc6hDecodePush)
{
    let tid = Swag.Shader.globalInvocationId()
    if tid[0] >= push.columns or tid[1] >= push.rows
    {
        return
    }

    let at = (tid[1] * push.columns + tid[0]) * 4
    var bits = BlockWordBits{words: cast(U32x4, [push.source[at], push.source[at + 1],
                                                push.source[at + 2], push.source[at + 3]])}
    let prefix = bits.words[0] & 31
    var pixels: [16, 3] u32
    if push.signed != 0
    {
        decodeBc6hColors!{true, BlockWordBits, u32}(ref bits, prefix, ref pixels)
    }
    else
    {
        decodeBc6hColors!{false, BlockWordBits, u32}(ref bits, prefix, ref pixels)
    }

    let x = tid[0] * 4
    let y = tid[1] * 4
    let columns = Math.min(4_u32, push.width - x)
    for row in Math.min(4_u32, push.height - y)
    {
        let sourceY = y + row
        let targetY = push.topDown != 0 ? push.height - sourceY - 1 : sourceY
        for pair in (columns + 1) / 2
        {
            // Row padding makes each pair of RGBF16 texels own exactly three words.
            let column = pair * 2
            let first = row * 4 + column
            let target = (targetY * push.paddedWidth + x + column) / 2 * 3
            push.target[target] = pixels[first, 0] | (pixels[first, 1] << 16)
            if column + 1 < columns
            {
                let second = first + 1
                push.target[target + 1] = pixels[first, 2] | (pixels[second, 0] << 16)
                push.target[target + 2] = pixels[second, 1] | (pixels[second, 2] << 16)
            }
            else
            {
                push.target[target + 1] = pixels[first, 2]
                push.target[target + 2] = 0
            }
        }
    }
}

func decodeBc6hGpu(compute: *Gpu.ComputeContext, source: [..] const u8, target: [..] u8,
                   width, height, signed, topDown: u32) fail
    where waits
{
    let columns = (width + 3) / 4
    let rows = (height + 3) / 4
    let paddedWidth = (width + 1) & ~1_u32
    let shader = Swag.Shader.of!{Bc6hDecodePush}(decodeBc6hBlocks)
    let bind = func|width, height, paddedWidth, columns, rows, signed, topDown|
                   (src: Gpu.Canvas.ConstElements!{u32}, dst: Gpu.Canvas.Elements!{u32})->Bc6hDecodePush
    {
        return {src, dst, width, height, paddedWidth, columns, rows, signed, topDown}
    }

    if width == paddedWidth
    {
        try compute.dispatchTransformBytes(shader, source, target, bind, columns, rows)
    }
    else
    {
        let stride = cast(u64, width) * 6
        let paddedStride = stride + 6
        var padded: Array!{u8}
        padded.resize(paddedStride * height)
        try compute.dispatchTransformBytes(shader, source, padded.toSlice(), bind, columns, rows)
        for row in cast(u64, height)
        {
            Slice.copy(target[row * stride until (row + 1) * stride],
                       padded.toSlice()[row * paddedStride until row * paddedStride + stride])
        }
    }
}

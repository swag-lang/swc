#global #[Swag.StrictSafety]
#global namespace Basisu

using Core, Core.Math

// Packed native palette words, selector entries, then the indices of the color and alpha slices.
struct Etc1sPixels
{
    words: Array!{u32}
    selectorAt, colorAt, alphaAt: u32
    topDown: bool
}

private struct Etc1sPush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    width, height, columns, rows, selectorAt, colorAt, alphaAt, topDown: u32
}

#[Swag.Shader.Compute(8, 8)]
private func synthesizeEtc1s(push: Etc1sPush)
{
    let tid = Swag.Shader.globalInvocationId()
    if tid[0] >= push.columns or tid[1] >= push.rows
    {
        return
    }

    let block = tid[1] * push.columns + tid[0]
    let color = push.source[push.colorAt + block]
    let colorPalette = (color & 65535) * 4
    let colorSelector = push.source[push.selectorAt + (color >> 16)]
    var alphaPalette, alphaSelector: u32
    if push.alphaAt != 0
    {
        let alpha = push.source[push.alphaAt + block]
        alphaPalette = (alpha & 65535) * 4
        alphaSelector = push.source[push.selectorAt + (alpha >> 16)]
    }

    let x = tid[0] * 4
    let y = tid[1] * 4
    for row in Math.min(4_u32, push.height - y)
    {
        let sourceY = y + row
        let targetY = push.topDown != 0 ? push.height - sourceY - 1 : sourceY
        for column in Math.min(4_u32, push.width - x)
        {
            let at = (row * 4 + column) * 2
            let key = (colorSelector >> at) & 3
            var pixel = push.source[colorPalette + key]
            if push.alphaAt != 0
            {
                let alphaKey = (alphaSelector >> at) & 3
                let green = (push.source[alphaPalette + alphaKey] >> 8) & 255
                pixel = (pixel & 0x00FFFFFF) | (green << 24)
            }

            push.target[targetY * push.width + x + column] = pixel
        }
    }
}

func synthesizeEtc1sGpu(image: *Image, prepared: *const Etc1sPixels, device: Gpu.IDevice) fail
    where waits
{
    let width = cast(u32, image.width)
    let height = cast(u32, image.height)
    let columns = (width + 3) / 4
    let rows = (height + 3) / 4
    let push = Etc1sPush{width: width, height: height, columns: columns, rows: rows,
                         selectorAt: prepared.selectorAt, colorAt: prepared.colorAt, alphaAt: prepared.alphaAt,
                         topDown: cast(u32, prepared.topDown)}
    let bind = func|push|(source: Gpu.Canvas.ConstElements!{u32}, target: Gpu.Canvas.Elements!{u32})->Etc1sPush
    {
        var result = push
        result.source = source
        result.target = target
        return result
    }

    var compute: Gpu.ComputeContext
    try compute.open(device)
    defer compute.close()
    try compute.dispatchTransformBytes(Swag.Shader.of!{Etc1sPush}(synthesizeEtc1s),
                                       Slice.asBytes(prepared.words.toSlice()), image.pixels.toSlice(),
                                       bind, columns, rows)
}

func synthesizeEtc1sHardware(image: *Image, prepared: *const Etc1sPixels) fail
    where ends image.pixels
    where waits
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
    defer Gpu.VulkanDevice.close(device)
    image.allocPixels()
    try synthesizeEtc1sGpu(image, prepared, device)
}

#global #[Swag.StrictSafety]

using Core

private struct GrayscaleFloatPush
{
    pixels:            Gpu.Canvas.Elements!{u32}
    pixelCount, width: u32
    channels:          u32
    amount:            f32
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func grayscaleFloatShader(push: GrayscaleFloatPush)
{
    let cell = Swag.Shader.globalInvocationId()
    let pixel = cell.y * push.width + cell.x
    if cell.x >= push.width or pixel >= push.pixelCount
    {
        return
    }

    let at = pixel * push.channels
    let color = PixelValue{cast #bit(f32, push.pixels[at]),
                           cast #bit(f32, push.pixels[at + 1]),
                           cast #bit(f32, push.pixels[at + 2])}
    let gray = blendLogicalGrayscale!{true}(color, push.amount)
    push.pixels[at]     = cast #bit(u32, gray.r)
    push.pixels[at + 1] = cast #bit(u32, gray.g)
    push.pixels[at + 2] = cast #bit(u32, gray.b)
}

internal impl Image
{
    mtd grayscaleFloatGpu(device: Gpu.IDevice, amount: f32) fail
        where lends me
        where waits
    {
        if not supportsGrayscaleFloat32(device)
        {
            fail ImageProcessingError{"GPU floating-point grayscale needs strict 32-bit floating-point controls"}
        }

        let count = cast(u32, .byteCount / .bytesPerPixel)
        let width = Math.min(count, 4096_u32)
        let height = (count + width - 1) / width
        let push = GrayscaleFloatPush{pixelCount: count, width: width,
                                       channels: .pixelFormat.channels(), amount: amount}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->GrayscaleFloatPush
        {
            var parameters = push
            parameters.pixels = target
            return parameters
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{GrayscaleFloatPush}(grayscaleFloatShader),
                                        .pixels.toSlice(), bind, width, height)
    }
}

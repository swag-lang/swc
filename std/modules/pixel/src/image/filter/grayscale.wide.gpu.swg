#global #[Swag.StrictSafety]

using Core, Core.Math.Simd

private struct GrayscaleWidePush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    normalized: Gpu.Canvas.ConstElements!{f32}
    pixels, gridWidth, channels: u32
    amount: f32
}

private func wideGraySample(source: Gpu.Canvas.ConstElements!{u32}, sample: u32)->u32
    => (source[sample / 2] >> ((sample & 1) * 16)) & 65535

private func wideGrayscaleColor(push: GrayscaleWidePush, pixel: u32)->U32x4
{
    let start = pixel * push.channels
    let red = push.normalized[wideGraySample(push.source, start)]
    let green = push.normalized[wideGraySample(push.source, start + 1)]
    let blue = push.normalized[wideGraySample(push.source, start + 2)]
    let gray = logicalGrayscaleLuminance(red, green, blue)
    var alpha: u32
    if push.channels == 4
    {
        alpha = wideGraySample(push.source, start + 3)
    }

    // Native lerp returns the endpoint verbatim. Shader lerp drops that branch.
    if push.amount == 1.0
    {
        let value = quantizePackedNormalized(gray, 65535)
        return cast(U32x4, [value, value, value, alpha])
    }

    return cast(U32x4, [quantizePackedNormalized(Math.lerp(red, gray, push.amount), 65535),
                        quantizePackedNormalized(Math.lerp(green, gray, push.amount), 65535),
                        quantizePackedNormalized(Math.lerp(blue, gray, push.amount), 65535), alpha])
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func grayscaleWideShader(push: GrayscaleWidePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.gridWidth
    {
        return
    }

    let pair = cell.y * push.gridWidth + cell.x
    let pixel = pair * 2
    if pixel >= push.pixels
    {
        return
    }

    // Two pixels align to whole words for both layouts. The second pixel is
    // absent at an odd tail and its unused halfword stays zero.
    let first = wideGrayscaleColor(push, pixel)
    let hasSecond = pixel + 1 < push.pixels
    var second: U32x4
    if hasSecond
    {
        second = wideGrayscaleColor(push, pixel + 1)
    }

    let at = pair * push.channels
    push.target[at] = first[0] | (first[1] << 16)
    if push.channels == 3
    {
        push.target[at + 1] = first[2] | (second[0] << 16)
        if hasSecond
        {
            push.target[at + 2] = second[1] | (second[2] << 16)
        }
    }
    else
    {
        push.target[at + 1] = first[2] | (first[3] << 16)
        if hasSecond
        {
            push.target[at + 2] = second[0] | (second[1] << 16)
            push.target[at + 3] = second[2] | (second[3] << 16)
        }
    }
}

internal func supportsGrayscaleFloat32(device: Gpu.IDevice)->bool
{
    let features = device.features()
    return features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
}

internal impl Image
{
    mtd grayscaleWideGpu(device: Gpu.IDevice, amount: f32) fail
        where lends me
        where waits
    {
        if not supportsGrayscaleFloat32(device)
        {
            fail ImageProcessingError{"GPU 16-bit grayscale needs strict 32-bit floating-point controls"}
        }

        let input = try uploadPackedComputeSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)
        let lookup = try uploadPackedNormalizedLookup(device, 16)
        defer releaseImageComputeBuffer(device, lookup)

        let pixels = cast(u32, .byteCount / .bytesPerPixel)
        let pairs = (pixels + 1) / 2
        let width = Math.min(pairs, 4096_u32)
        let height = (pairs + width - 1) / width
        let push = GrayscaleWidePush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                      normalized: try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(lookup.descriptor),
                                      pixels: pixels, gridWidth: width, channels: .pixelFormat.channels(), amount: amount}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->GrayscaleWidePush
        {
            var parameters = push
            parameters.target = target
            return parameters
        }

        try .writePackedCompute(Swag.Shader.of!{GrayscaleWidePush}(grayscaleWideShader), bind, width, height, device)
    }
}

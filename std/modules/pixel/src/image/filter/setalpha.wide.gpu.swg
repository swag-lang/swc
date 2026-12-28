#global #[Swag.StrictSafety]

using Core

private const WideAlphaMask = 0xFFFF_u32

private struct SetPremultipliedAlpha16Push
{
    pixels:                    Gpu.Canvas.Elements!{u32}
    normalized:                Gpu.Canvas.ConstElements!{f32}
    count, width, gray:        u32
    replacementCode:           u32
    replacement:               f32
}

private func reassociateChannel16(sample: f32, oldAlpha: u32, replacement: f32)->f32
{
    let logical = cast #bit(f32, divideFiniteFloatBits(cast #bit(u32, sample), oldAlpha))
    return logical * replacement
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func setPremultipliedAlpha16Shader(push: SetPremultipliedAlpha16Push)
{
    let cell = Swag.Shader.globalInvocationId()
    let index = cell.y * push.width + cell.x
    if cell.x >= push.width or index >= push.count
    {
        return
    }

    // One invocation owns the whole GrayAlpha16 word or both RGBA16 words.
    let gray   = push.gray != 0
    let at     = gray ? index : 2 * index
    let first  = push.pixels[at]
    let second = gray ? first : push.pixels[at + 1]
    let alpha  = second >> 16
    let outputAlpha = push.replacementCode << 16
    var red, green, blue: u32
    if alpha != 0 and push.replacementCode != 0
    {
        let oldAlpha = cast #bit(u32, push.normalized[alpha])
        let firstChannel = reassociateChannel16(push.normalized[first & WideAlphaMask], oldAlpha, push.replacement)
        if gray
        {
            // The native GrayAlpha16 writer applies luminance after associating the channels.
            red = quantizePackedNormalized(pixelLuminance({firstChannel, firstChannel, firstChannel, push.replacement}), WideAlphaMask)
        }
        else
        {
            red   = quantizePackedNormalized(firstChannel, WideAlphaMask)
            green = quantizePackedNormalized(reassociateChannel16(push.normalized[first >> 16], oldAlpha, push.replacement), WideAlphaMask)
            blue  = quantizePackedNormalized(reassociateChannel16(push.normalized[second & WideAlphaMask], oldAlpha, push.replacement), WideAlphaMask)
        }
    }

    if gray
    {
        push.pixels[at] = red | outputAlpha
    }
    else
    {
        push.pixels[at]     = red | (green << 16)
        push.pixels[at + 1] = blue | outputAlpha
    }
}

internal func supportsPremultipliedAlpha16Gpu(device: Gpu.IDevice)->bool
{
    let features = device.features()
    return features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
}

internal impl Image
{
    mtd setPremultipliedAlpha16Gpu(value: u8, device: Gpu.IDevice) fail
        where lends me
        where waits
    {
        if not supportsPremultipliedAlpha16Gpu(device)
        {
            fail ImageProcessingError{"GPU premultiplied 16-bit alpha writes need strict 32-bit floating-point controls"}
        }

        let count = cast(u32, .byteCount / .bytesPerPixel)
        let width = Math.min(count, 4096_u32)
        let height = (count + width - 1) / width
        var push = SetPremultipliedAlpha16Push{count: count, width: width,
                                               gray: .pixelFormat == .GrayAlpha16 ? 1 : 0,
                                               replacementCode: cast(u32, value) * 257,
                                               replacement: cast(f32, value) / 255.0}

        var lookup: ImageComputeBuffer
        defer if lookup.handle.id { releaseImageComputeBuffer(device, lookup) }
        if value != 0
        {
            lookup = try uploadPackedNormalizedLookup(device, 16)
            push.normalized = try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(lookup.descriptor)
        }

        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->SetPremultipliedAlpha16Push
        {
            var parameters = push
            parameters.pixels = target
            return parameters
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchBufferBytes(Swag.Shader.of!{SetPremultipliedAlpha16Push}(setPremultipliedAlpha16Shader),
                                        .pixels.toSlice(), bind, width, height)
    }
}

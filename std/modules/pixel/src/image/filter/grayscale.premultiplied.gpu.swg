#global #[Swag.StrictSafety]

using Core

private struct PremultipliedGrayscalePush
{
    pixels:                    Gpu.Canvas.Elements!{u32}
    normalized:                Gpu.Canvas.ConstElements!{f32}
    pixelCount, width:         u32
    blueFirst:                 u32
    amount:                    f32
}

private func unassociateGrayscaleSample(sample: f32, coverage: u32)->f32
    => cast #bit(f32, divideFiniteFloatBits(cast #bit(u32, sample), coverage))

private func premultipliedGrayscaleChannels!{Maximum: u32}(push: PremultipliedGrayscalePush, red, green, blue, alpha: u32)
    ->struct { red, green, blue: u32 }
{
    if alpha == 0
    {
        // For a nonzero blend the eager logical read clears hidden colors.
        return {0, 0, 0}
    }

    let coverage = push.normalized[alpha]
    var color = PixelValue{push.normalized[red], push.normalized[green], push.normalized[blue], coverage}
    if alpha != Maximum
    {
        let bits = cast #bit(u32, coverage)
        color.r = unassociateGrayscaleSample(color.r, bits)
        color.g = unassociateGrayscaleSample(color.g, bits)
        color.b = unassociateGrayscaleSample(color.b, bits)
    }

    // The logical channels can exceed one for stored colors above alpha.
    // The eager write clamps after the blend and reassociation.
    let gray = blendLogicalGrayscale(color, push.amount)
    return {quantizePackedNormalized(gray.r * coverage, Maximum),
            quantizePackedNormalized(gray.g * coverage, Maximum),
            quantizePackedNormalized(gray.b * coverage, Maximum)}
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func grayscalePremultipliedShader!{Wide: bool}(push: PremultipliedGrayscalePush)
{
    let cell = Swag.Shader.globalInvocationId()
    let index = cell.y * push.width + cell.x
    if cell.x >= push.width or index >= push.pixelCount
    {
        return
    }

    #static if Wide
    {
        // Each invocation owns both words of a single RGBA16 pixel.
        let at = 2 * index
        let first = push.pixels[at]
        let last  = push.pixels[at + 1]
        let rgb = premultipliedGrayscaleChannels!{65535}(push, first & 65535, first >> 16, last & 65535, last >> 16)
        push.pixels[at]     = rgb.red | (rgb.green << 16)
        push.pixels[at + 1] = (last & 0xFFFF_0000_u32) | rgb.blue
    }
    else
    {
        let word = push.pixels[index]
        let low  = word & 255
        let high = (word >> 16) & 255
        let blueFirst = push.blueFirst != 0
        let rgb = premultipliedGrayscaleChannels!{255}(push, blueFirst ? high : low, (word >> 8) & 255,
                                                       blueFirst ? low : high, word >> 24)
        let first = blueFirst ? rgb.blue : rgb.red
        let last  = blueFirst ? rgb.red : rgb.blue
        push.pixels[index] = (word & 0xFF00_0000_u32) | first | (rgb.green << 8) | (last << 16)
    }
}

internal impl Image
{
    mtd grayscalePremultipliedGpu(device: Gpu.IDevice, amount: f32) fail
        where lends me
        where waits
    {
        if not supportsGrayscaleFloat32(device)
        {
            fail ImageProcessingError{"GPU premultiplied grayscale needs strict 32-bit floating-point controls"}
        }

        let bits = .pixelFormat.bitDepth()
        let lookup = try uploadPackedNormalizedLookup(device, bits)
        defer releaseImageComputeBuffer(device, lookup)
        let count = cast(u32, .byteCount / .bytesPerPixel)
        let width = Math.min(count, 4096_u32)
        let height = (count + width - 1) / width
        let push = PremultipliedGrayscalePush{normalized: try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(lookup.descriptor),
                                               pixelCount: count, width: width,
                                               blueFirst: .pixelFormat == .BGRA8 ? 1_u32 : 0_u32, amount: amount}
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->PremultipliedGrayscalePush
        {
            var parameters = push
            parameters.pixels = target
            return parameters
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let shader = bits == 16 ? Swag.Shader.of!{PremultipliedGrayscalePush, .Compute}(grayscalePremultipliedShader!{true}) :
                                 Swag.Shader.of!{PremultipliedGrayscalePush, .Compute}(grayscalePremultipliedShader!{false})
        try compute.dispatchBufferBytes(shader, .pixels.toSlice(), bind, width, height)
    }
}

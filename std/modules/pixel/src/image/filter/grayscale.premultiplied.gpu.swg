#global #[Swag.StrictSafety]

using Core

private struct PremultipliedGrayscalePush
{
    pixels:                    Gpu.Canvas.Elements!{u32}
    source:                    Gpu.Canvas.ConstElements!{u32}
    normalized:                Gpu.Canvas.ConstElements!{f32}
    count, width:              u32
    blueFirst:                 u32
    amount:                    f32
}

private func unassociateGrayscaleSample(sample: f32, coverage: u32)->f32
    => cast #bit(f32, divideFiniteFloatBits(cast #bit(u32, sample), coverage))

private func reassociatedGrayscale!{Maximum: u32, Gray: bool = false}(push: PremultipliedGrayscalePush, red, green, blue, alpha: u32)
    ->PixelValue
{
    if alpha == 0
    {
        // For a nonzero blend the eager logical read clears hidden colors.
        return {0, 0, 0, 0}
    }

    let coverage = push.normalized[alpha]
    var color = PixelValue{push.normalized[red], push.normalized[green], push.normalized[blue], coverage}
    if alpha != Maximum
    {
        let bits = cast #bit(u32, coverage)
        color.r = unassociateGrayscaleSample(color.r, bits)
        #static if Gray
        {
            color.g = color.r
            color.b = color.r
        }
        else
        {
            color.g = unassociateGrayscaleSample(color.g, bits)
            color.b = unassociateGrayscaleSample(color.b, bits)
        }
    }

    // The logical channels can exceed one for stored colors above alpha.
    // The eager write clamps after the blend and reassociation.
    let gray = blendLogicalGrayscale(color, push.amount)
    return {gray.r * coverage, gray.g * coverage, gray.b * coverage, coverage}
}

private func premultipliedGrayscaleChannels!{Maximum: u32}(push: PremultipliedGrayscalePush, red, green, blue, alpha: u32)
    ->struct { red, green, blue: u32 }
{
    let color = reassociatedGrayscale!{Maximum}(push, red, green, blue, alpha)
    return {quantizePackedNormalized(color.r, Maximum),
            quantizePackedNormalized(color.g, Maximum),
            quantizePackedNormalized(color.b, Maximum)}
}

private func premultipliedGrayWord!{Bits: u32}(push: PremultipliedGrayscalePush, packed: u32)->u32
{
    const Maximum = (1_u32 << Bits) - 1
    let gray = packed & Maximum
    let alpha = (packed >> Bits) & Maximum
    let color = reassociatedGrayscale!{Maximum, true}(push, gray, gray, gray, alpha)
    // Native GrayAlpha storage applies luminance to the reassociated channels.
    let code = quantizePackedNormalized(pixelLuminance(color), Maximum)
    return code | (alpha << Bits)
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func grayscalePremultipliedShader!{Wide: bool, Gray: bool = false}(push: PremultipliedGrayscalePush)
{
    let cell = Swag.Shader.globalInvocationId()
    let index = cell.y * push.width + cell.x
    if cell.x >= push.width or index >= push.count
    {
        return
    }

    #static if Gray
    {
        #static if Wide
        {
            let word = push.pixels[index]
            push.pixels[index] = premultipliedGrayWord!{16}(push, word)
        }
        else
        {
            // Two GrayAlpha8 pixels share one word. The missing last pixel is padded with zero.
            let word = push.source[index]
            let first = premultipliedGrayWord!{8}(push, word)
            let last  = premultipliedGrayWord!{8}(push, word >> 16)
            push.pixels[index] = first | (last << 16)
        }
    }
    else if Wide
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
        let gray = .pixelFormat.isGrayscale()
        let grayByte = gray and bits == 8
        let count = grayByte ? cast(u32, (.byteCount + 3) / 4) : cast(u32, .byteCount / .bytesPerPixel)
        let width = Math.min(count, 4096_u32)
        let height = (count + width - 1) / width
        var push = PremultipliedGrayscalePush{normalized: try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(lookup.descriptor),
                                               count: count, width: width,
                                               blueFirst: .pixelFormat == .BGRA8 ? 1_u32 : 0_u32, amount: amount}
        var input: ImageComputeBuffer
        defer if input.handle.id { releaseImageComputeBuffer(device, input) }
        if grayByte
        {
            input = try uploadPackedComputeSource(device, .pixels.toSlice())
            push.source = try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor)
        }
        let bind = func|push|(target: Gpu.Canvas.Elements!{u32})->PremultipliedGrayscalePush
        {
            var parameters = push
            parameters.pixels = target
            return parameters
        }

        if grayByte
        {
            let shader = Swag.Shader.of!{PremultipliedGrayscalePush, .Compute}(grayscalePremultipliedShader!{false, true})
            try .writePackedCompute(shader, bind, width, height, device)
            return
        }

        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        var shader: *const Swag.Shader.Code
        if gray
        {
            shader = Swag.Shader.of!{PremultipliedGrayscalePush, .Compute}(grayscalePremultipliedShader!{true, true})
        }
        else
        {
            shader = bits == 16 ? Swag.Shader.of!{PremultipliedGrayscalePush, .Compute}(grayscalePremultipliedShader!{true}) :
                                 Swag.Shader.of!{PremultipliedGrayscalePush, .Compute}(grayscalePremultipliedShader!{false})
        }
        try compute.dispatchBufferBytes(shader, .pixels.toSlice(), bind, width, height)
    }
}

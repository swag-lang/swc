#global #[Swag.StrictSafety]

private struct PremultipliedGrayscalePush
{
    pixels: Gpu.Canvas.Elements!{u32}
    normalized: Gpu.Canvas.ConstElements!{f32}
    width, height, blueFirst: u32
    amount: f32
}

private func unassociateGrayscaleSample(sample: f32, coverage: u32)->f32
    => cast #bit(f32, divideFiniteFloatBits(cast #bit(u32, sample), coverage))

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func grayscalePremultipliedShader(push: PremultipliedGrayscalePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = cell.y * push.width + cell.x
    let word = push.pixels[index]
    let alpha = word >> 24
    if not alpha
    {
        // For a nonzero blend the eager logical read clears hidden colors.
        push.pixels[index] = 0
        return
    }

    let low = word & 255
    let high = (word >> 16) & 255
    let blueFirst = push.blueFirst != 0
    let coverage = push.normalized[alpha]
    var color = PixelValue{push.normalized[blueFirst ? high : low],
                           push.normalized[(word >> 8) & 255],
                           push.normalized[blueFirst ? low : high], coverage}
    if alpha != 255
    {
        let bits = cast #bit(u32, coverage)
        color.r = unassociateGrayscaleSample(color.r, bits)
        color.g = unassociateGrayscaleSample(color.g, bits)
        color.b = unassociateGrayscaleSample(color.b, bits)
    }

    let gray = blendLogicalGrayscale(color, push.amount)
    let red = quantizePackedNormalized(gray.r * coverage, 255)
    let green = quantizePackedNormalized(gray.g * coverage, 255)
    let blue = quantizePackedNormalized(gray.b * coverage, 255)
    let first = blueFirst ? blue : red
    let last = blueFirst ? red : blue
    push.pixels[index] = (word & 0xFF00_0000_u32) | first | (green << 8) | (last << 16)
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

        let lookup = try uploadPackedNormalizedLookup(device, 8)
        defer releaseImageComputeBuffer(device, lookup)
        let push = PremultipliedGrayscalePush{normalized: try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(lookup.descriptor),
                                               width: cast(u32, .width), height: cast(u32, .height),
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
        try compute.dispatchBufferBytes(Swag.Shader.of!{PremultipliedGrayscalePush}(grayscalePremultipliedShader),
                                        .pixels.toSlice(), bind, push.width, push.height)
    }
}

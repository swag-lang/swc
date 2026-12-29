#global #[Swag.StrictSafety]

using Core

private struct GrayKernelPush
{
    source: Gpu.Canvas.ConstElements!{u32}
    target: Gpu.Canvas.Elements!{u32}
    normalized: Gpu.Canvas.ConstElements!{f32}
    width, height, size: s32
    divisor: s32    // Negative when normalizing by accumulated source alpha.
    weights: [25] s32
}

#assert(#sizeof(GrayKernelPush) == 128)

private func readGrayKernelPixel!{PixelBits: u32}(source: Gpu.Canvas.ConstElements!{u32}, pixel: u32)->u32
{
    #static if PixelBits == 32
    {
        return source[pixel]
    }
    else
    {
        const Lanes = 32 / PixelBits
        const Mask = (1_u32 << PixelBits) - 1
        return (source[pixel / Lanes] >> ((pixel % Lanes) * PixelBits)) & Mask
    }
}

#[Swag.StrictFloat]
private func convolvedGrayPixel!{Bits: u32, Alpha: bool}(push: GrayKernelPush, index: u32)->u32
{
    const PixelBits = Alpha ? Bits * 2 : Bits
    const GrayMask = (1_u32 << Bits) - 1
    let x = cast(s32, index % cast(u32, push.width))
    let y = cast(s32, index / cast(u32, push.width))
    let radius = push.size / 2
    let weighted = Alpha and push.divisor < 0

    var sum, coverage: f32
    for row in push.size
    {
        let start = kernelSourceRow(y, radius, row, push.height) * push.width
        for column in push.size
        {
            let source = cast(u32, start + kernelSourceColumn(x, radius, column, push.width))
            let sample = readGrayKernelPixel!{PixelBits}(push.source, source)
            var weight = cast(f32, push.weights[row * push.size + column])
            if weighted
            {
                weight *= push.normalized[sample >> Bits]
                coverage += weight
            }
            sum += push.normalized[sample & GrayMask] * weight
        }
    }

    let center = readGrayKernelPixel!{PixelBits}(push.source, index)
    if weighted and coverage == 0
    {
        // With no visible samples the native kernel keeps the hidden gray.
        return center
    }

    let divisor = weighted ? coverage : cast(f32, push.divisor)
    if divisor != 1
    {
        // A device's division can approximate the quotient. A one-ULP shift
        // near a half-code must not change the stored sample.
        sum = cast #bit(f32, divideFiniteFloatBits(cast #bit(u32, sum), cast #bit(u32, divisor)))
    }

    let gray = quantizePackedNormalized(logicalGrayscaleLuminance(sum, sum, sum), GrayMask)
    return (center & ~GrayMask) | gray
}

private func convolvePackedGray!{Bits: u32, Alpha: bool}(push: GrayKernelPush)
{
    const PixelBits = Alpha ? Bits * 2 : Bits
    const Lanes = 32 / PixelBits
    let cell = Swag.Shader.globalInvocationId()
    let pixels = cast(u32, push.width) * cast(u32, push.height)
    let gridWidth = Math.min((pixels + Lanes - 1) / Lanes, 4096_u32)
    if cell.x >= gridWidth
    {
        return
    }

    let word = cell.y * gridWidth + cell.x
    let first = word * Lanes
    if first >= pixels
    {
        return
    }

    var packed: u32
    for lane in Lanes where first + lane < pixels
    {
        packed |= convolvedGrayPixel!{Bits, Alpha}(push, first + lane) << (lane * PixelBits)
    }
    var target = push.target
    target[word] = packed
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func convolveGray8(push: GrayKernelPush)
{
    convolvePackedGray!{8, false}(push)
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func convolveGray16(push: GrayKernelPush)
{
    convolvePackedGray!{16, false}(push)
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func convolveGrayAlpha8(push: GrayKernelPush)
{
    convolvePackedGray!{8, true}(push)
}

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func convolveGrayAlpha16(push: GrayKernelPush)
{
    convolvePackedGray!{16, true}(push)
}

internal func supportsGrayKernel(device: Gpu.IDevice)->bool
{
    let features = device.features()
    return features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
}

internal impl Image
{
    mtd const convolvePackedGrayGpu(weights: [25] s32, size, divisor: s32, device: Gpu.IDevice)->Image fail
        where waits
    {
        if not supportsGrayKernel(device)
        {
            fail ImageProcessingError{"GPU integer gray convolution needs strict 32-bit floating-point controls"}
        }

        let input = try uploadPackedComputeSource(device, .pixels.toSlice())
        defer releaseImageComputeBuffer(device, input)
        let lookup = try uploadPackedNormalizedLookup(device, .pixelFormat.bitDepth())
        defer releaseImageComputeBuffer(device, lookup)

        var push = GrayKernelPush{source: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                  normalized: try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(lookup.descriptor),
                                  width: .width, height: .height, size: size, divisor: divisor, weights: weights}
        let bind = func|ref push|(target: Gpu.Canvas.Elements!{u32})->GrayKernelPush
        {
            var args = push
            args.target = target
            return args
        }

        var shader: *const Swag.Shader.Code
        switch .pixelFormat
        {
        case .Gray8:       shader = Swag.Shader.of!{GrayKernelPush}(convolveGray8)
        case .Gray16:      shader = Swag.Shader.of!{GrayKernelPush}(convolveGray16)
        case .GrayAlpha8:  shader = Swag.Shader.of!{GrayKernelPush}(convolveGrayAlpha8)
        case .GrayAlpha16: shader = Swag.Shader.of!{GrayKernelPush}(convolveGrayAlpha16)
        default:           fail ImageProcessingError{"GPU integer gray convolution needs Gray or GrayAlpha pixels"}
        }
        let words = cast(u32, (.byteCount + 3) / 4)
        let width = Math.min(words, 4096_u32)
        let height = (words + width - 1) / width
        var result = .createSimilar(.width, .height)
        try result.writePackedCompute(shader, bind, width, height, device)
        return #move result
    }
}

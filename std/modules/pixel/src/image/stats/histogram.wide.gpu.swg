#global #[Swag.StrictSafety]

using Core

private const WideHistogramBins = 65536_u32

private struct WideColorHistogramPush
{
    counters: Gpu.Canvas.Elements!{u32}
    image: Gpu.Canvas.ConstElements!{u32}
    normalized: Gpu.Canvas.ConstElements!{f32}
    sourceWidth, channels: u32
    left, bottom, width, height: u32
    shadowCount, firstHighlight: u32
}

private func wideHistogramSample(image: Gpu.Canvas.ConstElements!{u32}, index: u32)->u32
    => (image[index / 2] >> ((index & 1) * 16)) & 65535

#[Swag.Shader.Compute(8, 8), Swag.Shader.StrictFloat32]
private func wideColorHistogramShader(push: WideColorHistogramPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let first = ((push.bottom + cell.y) * push.sourceWidth + push.left + cell.x) * push.channels
    let red = wideHistogramSample(push.image, first)
    let green = wideHistogramSample(push.image, first + 1)
    let blue = wideHistogramSample(push.image, first + 2)
    discard Swag.Shader.atomicAdd(ref push.counters[red], 1)
    discard Swag.Shader.atomicAdd(ref push.counters[WideHistogramBins + green], 1)
    discard Swag.Shader.atomicAdd(ref push.counters[2 * WideHistogramBins + blue], 1)
    if push.channels == 4
    {
        let alpha = wideHistogramSample(push.image, first + 3)
        discard Swag.Shader.atomicAdd(ref push.counters[3 * WideHistogramBins + alpha], 1)
    }

    // Use the host's luminance and bin formulas, including the bias addition.
    // These shared helpers follow the build's floating-point contraction policy.
    let value = PixelValue{push.normalized[red], push.normalized[green], push.normalized[blue], 1}
    let luminance = cast(u32, histogramBinPosition(pixelLuminance(value), 0, 65535, 65535))
    discard Swag.Shader.atomicAdd(ref push.counters[push.channels * WideHistogramBins + luminance], 1)

    let clip = (push.channels + 1) * WideHistogramBins
    if red >= push.firstHighlight or green >= push.firstHighlight or blue >= push.firstHighlight
    {
        discard Swag.Shader.atomicAdd(ref push.counters[clip + 1], 1)
    }
    else if red < push.shadowCount and green < push.shadowCount and blue < push.shadowCount
    {
        discard Swag.Shader.atomicAdd(ref push.counters[clip], 1)
    }
}

internal func supportsWideColorHistogram(device: Gpu.IDevice)->bool
{
    let features = device.features()
    return features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve
}

internal impl Image
{
    mtd const wideColorHistogramGpu(options: ImageHistogramOptions, device: Gpu.IDevice)->ImageHistogram fail
        where waits
    {
        if Swag.isCancelled()
        {
            fail ImageProcessingError{"Image histogram was cancelled"}
        }

        let area = countedRegion(me, options.region)
        if not area.width or not area.height
        {
            return ImageHistogram.create(.pixelFormat, options.thresholds)
        }
        if not supportsWideColorHistogram(device)
        {
            fail ImageProcessingError{"GPU 16-bit RGB histogram needs strict 32-bit floating-point controls"}
        }

        let input = try uploadPackedHistogram(me, device)
        defer releaseImageComputeBuffer(device, input)
        let lookup = try uploadPackedNormalizedLookup(device, 16)
        defer releaseImageComputeBuffer(device, lookup)

        let levels = integerHistogramClippingLevels(options.thresholds, WideHistogramBins)
        let push = WideColorHistogramPush{image: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                          normalized: try Gpu.Canvas.ConstElements!{f32}.fromDescriptor(lookup.descriptor),
                                          sourceWidth: cast(u32, .width), channels: .pixelFormat.channels(),
                                          left: cast(u32, area.x), bottom: cast(u32, .height - area.y - area.height),
                                          width: cast(u32, area.width), height: cast(u32, area.height),
                                          shadowCount: levels.shadowCount, firstHighlight: levels.firstHighlight}
        let bind = func|push|(storage: Gpu.Canvas.Elements!{u32})->WideColorHistogramPush
        {
            var args = push
            args.counters = storage
            return args
        }

        // Even counting the whole image within the packed storage limit
        // leaves every per-dispatch counter within u32.
        var counters: Array!{u32}
        counters.resize((push.channels + 1) * WideHistogramBins + 2)
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchToBuffer(wideColorHistogramShader, counters.toSlice(), bind, push.width, push.height)
        if Swag.isCancelled()
        {
            fail ImageProcessingError{"Image histogram was cancelled"}
        }

        var result = ImageHistogram.create(.pixelFormat, options.thresholds)
        result.setPackedColorCounts(counters.toSlice(), WideHistogramBins, push.channels, cast(u64, push.width) * push.height)
        return #move result
    }
}

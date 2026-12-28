#global #[Swag.StrictSafety]

using Core

private struct GrayHistogramPush
{
    counters: Gpu.Canvas.Elements!{u32}
    image: Gpu.Canvas.ConstElements!{u32}
    sourceWidth: u32
    left, bottom, width, height: u32
    bits, channels: u32
    shadowCount, firstHighlight: u32
}

private func readGrayHistogramSample(push: GrayHistogramPush, index, mask: u32)->u32
{
    let samplesPerWord = 32 / push.bits
    let word = push.image[index / samplesPerWord]
    return (word >> ((index % samplesPerWord) * push.bits)) & mask
}

#[Swag.Shader.Compute(8, 8)]
private func grayHistogramShader(push: GrayHistogramPush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let pixel = (push.bottom + cell.y) * push.sourceWidth + push.left + cell.x
    let first = pixel * push.channels
    let bins = 1_u32 << push.bits
    let gray = readGrayHistogramSample(push, first, bins - 1)
    discard Swag.Shader.atomicAdd(ref push.counters[gray], 1)
    if push.channels == 2
    {
        let alpha = readGrayHistogramSample(push, first + 1, bins - 1)
        discard Swag.Shader.atomicAdd(ref push.counters[bins + alpha], 1)
    }

    if gray >= push.firstHighlight
    {
        discard Swag.Shader.atomicAdd(ref push.counters[bins * push.channels + 1], 1)
    }
    else if gray < push.shadowCount
    {
        discard Swag.Shader.atomicAdd(ref push.counters[bins * push.channels], 1)
    }
}

internal impl Image
{
    mtd const grayHistogramGpu(options: ImageHistogramOptions, device: Gpu.IDevice)->ImageHistogram fail
        where waits
    {
        if Swag.isCancelled()
        {
            fail ImageProcessingError{"Image histogram was cancelled"}
        }

        var result = ImageHistogram.create(.pixelFormat, options.thresholds)
        let area = countedRegion(me, options.region)
        if area.width == 0 or area.height == 0
        {
            return #move result
        }

        let input = try uploadPackedHistogram(me, device)
        defer releaseImageComputeBuffer(device, input)
        let bits = .pixelFormat.bitDepth()
        let channels = cast(u32, .pixelFormat.channels())
        let bins = 1_u32 << bits
        let levels = integerHistogramClippingLevels(options.thresholds, bins)
        let push = GrayHistogramPush{image: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(input.descriptor),
                                     sourceWidth: cast(u32, .width), left: cast(u32, area.x),
                                     bottom: cast(u32, .height - area.y - area.height),
                                     width: cast(u32, area.width), height: cast(u32, area.height),
                                     bits: bits, channels: channels,
                                     shadowCount: levels.shadowCount, firstHighlight: levels.firstHighlight}
        let bind = func|push|(storage: Gpu.Canvas.Elements!{u32})->GrayHistogramPush
        {
            var args = push
            args.counters = storage
            return args
        }

        var counters: Array!{u32}
        counters.resize(bins * channels + 2)
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        try compute.dispatchToBuffer(grayHistogramShader, counters.toSlice(), bind, push.width, push.height)
        if Swag.isCancelled()
        {
            fail ImageProcessingError{"Image histogram was cancelled"}
        }

        result.setGrayCounts(counters.toSlice(), bins, channels, cast(u64, push.width) * push.height)
        return #move result
    }
}

private impl ImageHistogram
{
    mtd setGrayCounts(counters: [..] const u32, bins, channels: u32, pixelCount: u64)
    {
        .pixelCount = pixelCount
        .shadowPixels = counters[bins * channels]
        .highlightPixels = counters[bins * channels + 1]
        let gray = ref .channels[cast(u32, ImageChannel.Luminance)]
        gray.count = pixelCount
        for bin in bins
        {
            gray.bins[bin] = counters[bin]
        }

        if channels == 2
        {
            let alpha = ref .channels[cast(u32, ImageChannel.Alpha)]
            alpha.count = pixelCount
            for bin in bins
            {
                alpha.bins[bin] = counters[bins + bin]
            }
        }
        .summarize()
    }
}

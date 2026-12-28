#global #[Swag.StrictSafety]

using Core

private const ByteBinCount     = 256_u32
private const ByteShadowBin    = 5 * ByteBinCount
private const ByteHighBin      = ByteShadowBin + 1
internal const ByteHistogramCounterCount = ByteHighBin + 1
private const LumaTieWords     = ByteBinCount * ByteBinCount / 32

private struct HistogramImagePush
{
    counters:          Gpu.Canvas.Elements!{u32}
    image:             u32
    ties:              Gpu.Canvas.ConstElements!{u32}
    sourceWidth, channels: u32
    left, bottom:      u32
    width, height:     u32
    blueFirst:         u32
    shadowCount:       u32
    firstHighlight:    u32
}

// The common denominator of the Rec. 709 coefficients is 10,000.
internal func byteLumaNumerator(red, green, blue: u32)->u32 => 2126 * red + 7152 * green + 722 * blue

// Builds the rounding corrections for triples exactly halfway between two bins.
// Away from a tie, the nearest exact value on the numerator lattice is at least
// 0.0002 bins from a boundary. The native float rounding error is smaller than
// that distance. The exhaustive byte histogram test checks all triples.
internal func byteLumaTies(forGrayStorage = false)->[LumaTieWords] u32
{
    var result: #returntype
    for red in ByteBinCount
    {
        for green in ByteBinCount
        {
            // Dividing the coefficients by two leaves blue's coefficient 361. Its
            // inverse modulo 5000 is 3241, so at most one byte blue can make a tie.
            let incomplete = (1063 * red + 3576 * green) % 5000
            let blue       = ((7500 - incomplete) * 3241) % 5000
            if blue >= ByteBinCount
            {
                continue
            }

            let value = PixelValue{cast(f32, red) / 255.0, cast(f32, green) / 255.0, cast(f32, blue) / 255.0, 1}
            var nativeBin: u64
            if forGrayStorage
            {
                var gray: [1] u8
                writePixelValue(gray, .Gray8, value)
                nativeBin = gray[0]
            }
            else
            {
                nativeBin = histogramSampleIndex(pixelLuminance(value), 0, 255, 255)
            }
            let integerBin = (byteLumaNumerator(red, green, blue) + 5000) / 10000
            if nativeBin < integerBin
            {
                let bit = red * ByteBinCount + green
                result[bit / 32] |= 1_u32 << (bit % 32)
            }
        }
    }

    return result
}

internal func byteLuminanceLevel(red, green, blue: u32, ties: Gpu.Canvas.ConstElements!{u32})->u32
{
    let numerator = byteLumaNumerator(red, green, blue)
    var luminance = (numerator + 5000) / 10000
    if numerator % 10000 == 5000
    {
        let bit = red * ByteBinCount + green
        luminance -= (ties[bit / 32] >> (bit % 32)) & 1
    }
    return luminance
}

#[Swag.Shader.Compute(8, 8)]
private func byteHistogramShader(push: HistogramImagePush)
{
    let cell = Swag.Shader.globalInvocationId()
    if cell.x >= push.width or cell.y >= push.height
    {
        return
    }

    let index = (push.bottom + cell.y) * push.sourceWidth + push.left + cell.x
    let source = Swag.Shader.readBuffer!{u32}(0, 2, push.image)
    var word: u32
    if push.channels == 4
    {
        word = source[index]
    }
    else
    {
        let byteIndex = index * 3
        let shift = (byteIndex % 4) * 8
        word = source[byteIndex / 4] >> shift
        if shift >= 16
        {
            word |= source[byteIndex / 4 + 1] << (32 - shift)
        }
    }
    let low   = word & 255
    let green = (word >> 8) & 255
    let high  = (word >> 16) & 255
    let alpha = word >> 24
    let red   = push.blueFirst != 0 ? high : low
    let blue  = push.blueFirst != 0 ? low : high

    let luminance = byteLuminanceLevel(red, green, blue, push.ties)

    discard Swag.Shader.atomicAdd(ref push.counters[red], 1)
    discard Swag.Shader.atomicAdd(ref push.counters[ByteBinCount + green], 1)
    discard Swag.Shader.atomicAdd(ref push.counters[2 * ByteBinCount + blue], 1)
    if push.channels == 4
    {
        discard Swag.Shader.atomicAdd(ref push.counters[3 * ByteBinCount + alpha], 1)
    }
    discard Swag.Shader.atomicAdd(ref push.counters[4 * ByteBinCount + luminance], 1)
    if red >= push.firstHighlight or green >= push.firstHighlight or blue >= push.firstHighlight
    {
        discard Swag.Shader.atomicAdd(ref push.counters[ByteHighBin], 1)
    }
    else if red < push.shadowCount and green < push.shadowCount and blue < push.shadowCount
    {
        discard Swag.Shader.atomicAdd(ref push.counters[ByteShadowBin], 1)
    }
}

public impl Image
{
    // Counts samples and returns the histogram and the compute placement used.
    //
    // Cpu and Auto use the eager histogram implementation, including its partial count on
    // cancellation. Gpu supports straight packed integer formats within the compute extent limits.
    // RGB16 and RGBA16 require strict float32 controls to count a nonempty region. A supplied device
    // is borrowed. Cancellation or failure of a forced GPU call returns an error before publishing
    // a histogram.
    mtd const histogram(options: ImageHistogramOptions, placement: Swag.ComputePlacement, device: maybe *Gpu.VulkanDevice = null)->struct { histogram: ImageHistogram, placement: Swag.ComputePlacement } fail
        where waits
    {
        if placement != .Gpu
        {
            return {.histogram(options), .Cpu}
        }

        try .checkPackedHistogramGpu()
        if let borrowed = device
        {
            if not borrowed.hasHardwareCompute()
            {
                fail ImageProcessingError{"Image histogram needs a hardware compute device"}
            }
            return {try .packedHistogramGpu(options, borrowed), .Gpu}
        }

        let owned = try Gpu.VulkanDevice.open({requireHardwareCompute: true})
        defer Gpu.VulkanDevice.close(owned)
        return {try .packedHistogramGpu(options, owned), .Gpu}
    }
}

internal func uploadPackedHistogram(image: *const Image, device: Gpu.IDevice)->ImageComputeBuffer fail
{
    let bytes = image.pixels.toSlice()
    let aligned = bytes.count & ~3_u64
    let input = try createImageComputeBuffer(device, (bytes.count + 3) & ~3_u64, bytes[until aligned], .Storage)
    defer #fail releaseImageComputeBuffer(device, input)
    if aligned < bytes.count
    {
        var tail: [4] u8
        Slice.copy(tail[until bytes.count - aligned], bytes[aligned to])
        try device.writeBuffer(input.handle, aligned, tail)
    }
    return input
}

impl Image
{
    private mtd const checkPackedHistogramGpu() fail
    {
        try .checkPixelMapCompute()
        if not .pixelFormat.isNormalizedInteger() or .alphaMode != .Straight
        {
            fail ImageProcessingError{"GPU histogram needs straight packed 8- or 16-bit integer samples"}
        }
        if .width > 8 * 65535 or .height > 8 * 65535
        {
            fail ImageProcessingError{"Image histogram exceeds the supported compute extent"}
        }
    }

    internal mtd const packedHistogramGpu(options: ImageHistogramOptions, device: Gpu.IDevice)->ImageHistogram fail
        where waits
    {
        if .pixelFormat.isGrayscale()
        {
            return try .grayHistogramGpu(options, device)
        }
        if .pixelFormat.bitDepth() == 16
        {
            return try .wideColorHistogramGpu(options, device)
        }
        return try .byteHistogramGpu(options, device)
    }

    internal mtd const byteHistogramGpu(options: ImageHistogramOptions, device: Gpu.IDevice)->ImageHistogram fail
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

        let ties = byteLumaTies()
        let tieBytes = Slice.asBytes(ties)
        let tieBuffer = try device.createBuffer({size: tieBytes.count, usage: .Storage}, tieBytes)
        defer device.destroyBuffer(tieBuffer)
        let tieBinding = try device.createBufferDescriptor(tieBuffer, 0, tieBytes.count)
        defer device.destroyDescriptor(tieBinding)

        let push = try byteHistogramPush(input.descriptor, tieBinding, .width, .height, .pixelFormat, area, options.thresholds)

        // At most 128 MiB of packed pixels contributes, so every counter fits u32.
        var counters: [ByteHistogramCounterCount] u32
        var compute: Gpu.ComputeContext
        try compute.open(device)
        defer compute.close()
        let bind = func|push|(storage: Gpu.Canvas.Elements!{u32})->HistogramImagePush
        {
            var args = push
            args.counters = storage
            return args
        }

        try compute.dispatchToBuffer(byteHistogramShader, counters, bind, push.width, push.height)
        if Swag.isCancelled()
        {
            fail ImageProcessingError{"Image histogram was cancelled"}
        }

        result.setByteCounts(ref counters, cast(u64, push.width) * push.height)
        return #move result
    }
}

private func byteHistogramPush(image, ties: Gpu.Descriptor, sourceWidth, sourceHeight: s32, format: PixelFormat,
                               area: struct { x, y, width, height: s32 }, thresholds: ClippingThresholds)->HistogramImagePush fail
{
    let width  = cast(u32, area.width)
    let height = cast(u32, area.height)
    let levels = byteClippingLevels(thresholds)
    return {image: image.index, ties: try Gpu.Canvas.ConstElements!{u32}.fromDescriptor(ties), sourceWidth: cast(u32, sourceWidth),
            left: cast(u32, area.x), bottom: cast(u32, sourceHeight - area.y - area.height),
            width: width, height: height, channels: cast(u32, format.channels()),
            blueFirst: format == .BGRA8 or format == .BGR8 ? 1_u32 : 0_u32,
            shadowCount: levels.shadowCount, firstHighlight: levels.firstHighlight}
}

internal func byteClippingLevels(thresholds: ClippingThresholds)->struct { shadowCount, firstHighlight: u32 }
{
    return integerHistogramClippingLevels(thresholds, ByteBinCount)
}

internal func integerHistogramClippingLevels(thresholds: ClippingThresholds, bins: u32)->struct { shadowCount, firstHighlight: u32 }
{
    var result: #returntype = {0, bins}
    let divisor = cast(f32, bins - 1)
    for sample in bins
    {
        let value = cast(f32, sample) / divisor
        if thresholds.isShadow(value)
        {
            result.shadowCount = sample + 1
        }
        if thresholds.isHighlight(value)
        {
            result.firstHighlight = Math.min(result.firstHighlight, sample)
        }
    }
    return result
}

internal func recordByteHistogramGpu(commands: *Gpu.CommandList, compute: *Gpu.ComputeContext,
                                     image, ties, counters: Gpu.Descriptor, shape: *const Image,
                                     options: ImageHistogramOptions)->u64 fail
    where ends commands.commands
{
    let area = countedRegion(shape, options.region)
    if area.width == 0 or area.height == 0
    {
        return 0
    }

    var push = try byteHistogramPush(image, ties, shape.width, shape.height, shape.pixelFormat, area, options.thresholds)
    push.counters = try Gpu.Canvas.Elements!{u32}.fromDescriptor(counters)
    try compute.dispatch(commands, byteHistogramShader, push, push.width, push.height)
    return cast(u64, push.width) * push.height
}

internal impl ImageHistogram
{
    mtd setByteCounts(counters: *const ([ByteHistogramCounterCount] u32), pixelCount: u64)
    {
        .setPackedColorCounts(deref counters, ByteBinCount, 4, pixelCount)
    }

    mtd setPackedColorCounts(counters: [..] const u32, bins, luminanceChannel: u32, pixelCount: u64)
    {
        let clip = (luminanceChannel + 1) * bins
        .pixelCount      = pixelCount
        .shadowPixels    = counters[clip]
        .highlightPixels = counters[clip + 1]
        for ref channel, index in .channels
        {
            if channel.bins.isEmpty()
            {
                continue
            }
            let start = (index == cast(u32, ImageChannel.Luminance) ? luminanceChannel : index) * bins
            for bin in bins
            {
                channel.bins[bin] = counters[start + bin]
            }
            channel.count = pixelCount
        }
        .summarize()
    }
}

public impl ImageHistogram
{
    // Adds a region with the requested placement and reports completion and the processor used.
    // Gpu accepts the straight packed integer formats supported by [[Pixel.Image.histogram]].
    // Cancellation or failure before GPU readback leaves the existing counts intact.
    mtd add(image: *const Image, region: Math.Rectangle, placement: Swag.ComputePlacement,
            device: maybe *Gpu.VulkanDevice = null)->struct { completed: bool, placement: Swag.ComputePlacement } fail
        where lends me
        where waits
    {
        if placement != .Gpu
        {
            return {.add(image, region), .Cpu}
        }
        if image.pixelFormat != .pixelFormat
        {
            fail ImageProcessingError{"The image does not match the histogram"}
        }
        let addition = try image.histogram({region: region, thresholds: .thresholds}, .Gpu, device)
        try .mergeIntegerHistogram(ref addition.histogram)
        return {true, .Gpu}
    }
}

internal impl ImageHistogram
{
    // Both histograms describe the same packed integer format and clipping thresholds.
    mtd mergeIntegerHistogram(addition: *const ImageHistogram) fail
        where lends me
        where lends addition
    {
        if addition.pixelCount > Swag.U64.Max - .pixelCount
        {
            fail ImageProcessingError{"The accumulated image histogram exceeds the pixel count range"}
        }
        .pixelCount += addition.pixelCount
        .shadowPixels += addition.shadowPixels
        .highlightPixels += addition.highlightPixels
        for ref channel, index in .channels
        {
            let added = addition.channels[index].bins.toSlice()
            for i in added.count
            {
                channel.bins[i] += added[i]
            }
            channel.count += addition.channels[index].count
        }
        .summarize()
    }
}

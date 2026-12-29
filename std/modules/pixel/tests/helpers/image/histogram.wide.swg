#global #[Swag.StrictSafety]
using Core

private struct HistogramWideBoundary
{
    red, green, blue: u16
    fusedBin, separateBin: u32
}

private const WideHistogramBoundaries: [11] HistogramWideBoundary =
[
    {2500, 0, 0, 531, 531},
    {7500, 0, 0, 1595, 1595},
    {0, 13204, 0, 9444, 9444},
    {0, 0, 7500, 542, 542},
    {42395, 24643, 53804, 30523, 30523},
    {13747, 23417, 29045, 21767, 21768},
    {27726, 2112, 64009, 12027, 12027},
    {61001, 5338, 21509, 18340, 18339},
    {50117, 59378, 24882, 54919, 54918},
    {63964, 52572, 1818, 51329, 51329},
    {36251, 49377, 13658, 44008, 44007},
]

internal func wideHistogramInput(format: PixelFormat, width = 257, height = 257)->Image
{
    var image = Image.create(width, height, format)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "16-bit histogram", signature: 13})
    let data = image.pixels.toSlice()
    for pixel in image.byteCount / image.bytesPerPixel
    {
        let start = pixel * image.bytesPerPixel
        Slice.storeAt(data, start, cast #wrap(u16, pixel * 17))
        Slice.storeAt(data, start + 2, cast #wrap(u16, pixel * 2017 + 101))
        Slice.storeAt(data, start + 4, cast #wrap(u16, pixel * 38069 + 173))
        if format.hasAlpha()
        {
            Slice.storeAt(data, start + 6, cast #wrap(u16, pixel * 331 + 1))
        }
    }

    return image
}

private func runWideHistogram(image: *const Image, options: ImageHistogramOptions, device: Gpu.IDevice,
                              hardware: maybe *Gpu.VulkanDevice)->ImageHistogram fail
    where waits
{
    if let adapter = hardware
    {
        var result = try image.histogram(options, .Gpu, adapter)
        Swag.require(result.placement == .Gpu)
        return #move result.histogram
    }
    return try image.packedHistogramGpu(options, device)
}

private func verifyWideHistogramBoundaries(format: PixelFormat, device: Gpu.IDevice,
                                           hardware: maybe *Gpu.VulkanDevice) fail
    where waits
{
    var image = wideHistogramInput(format, cast(s32, WideHistogramBoundaries.count), 1)
    let data = image.pixels.toSlice()
    for sample, i in WideHistogramBoundaries
    {
        let start = i * image.bytesPerPixel
        Slice.storeAt(data, start, sample.red)
        Slice.storeAt(data, start + 2, sample.green)
        Slice.storeAt(data, start + 4, sample.blue)
    }

    let native = image.histogram()
    let accelerated = try runWideHistogram(ref image, {}, device, hardware)
    // These samples cover both sides of a boundary, including fixed-point
    // neighbors that land on the opposite side after native f32 evaluation.
    const UsesFusedMath = #run Swag.compiler().getBuildCfg()!.backend.math.fma
    for sample in WideHistogramBoundaries
    {
        let bin = UsesFusedMath ? sample.fusedBin : sample.separateBin
        let shown = accelerated.channel(.Luminance).bins[bin]
        let wanted = native.channel(.Luminance).bins[bin]
        if shown != 1 or wanted != 1
        {
            Swag.require(false, Format.toString("% RGB (%, %, %) bin %: CPU %, GPU %",
                                                format, sample.red, sample.green, sample.blue, bin, wanted, shown).toString())
        }
    }
    assertHistogramsMatch(ref accelerated, ref native)
}

private func verifyWideHistogramClips(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice) fail
    where waits
{
    const Samples: [5, 4] u16 = [[0, 0, 0, 65535], [16384, 16384, 16384, 65535], [16385, 0, 0, 65535],
                                 [0, 49151, 0, 0], [0, 0, 65535, 0]]
    var image = Image.create(5, 1, .RGBA16)
    for pixel in 5
    {
        for channel in 4
        {
            Slice.storeAt(image.pixels.toSlice(), (pixel * 4 + channel) * 2, Samples[pixel, channel])
        }
    }

    let options = ImageHistogramOptions{thresholds: {16384.0 / 65535.0, 49151.0 / 65535.0}}
    let native = image.histogram(options)
    let actual = try runWideHistogram(ref image, options, device, hardware)
    Swag.require(native.pixelCount == 5 and native.shadowPixels == 2 and native.highlightPixels == 2)
    assertHistogramsMatch(ref actual, ref native)
}

internal func verifyWideHistogramDevice(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    const Empty = Math.Rectangle{9999, 9999, 7, 9}
    for format in [PixelFormat.RGB16, .RGBA16]
    {
        let source = wideHistogramInput(format, 17, 9)
        let empty = try runWideHistogram(ref source, {region: Empty}, device, hardware)
        let emptyNative = source.histogram({region: Empty})
        assertHistogramsMatch(ref empty, ref emptyNative)

        if not supportsWideColorHistogram(device)
        {
            requireError(try runWideHistogram(ref source, {}, device, hardware), ImageProcessingError)
            continue
        }

        try verifyWideHistogramBoundaries(format, device, hardware)

        // Each stored channel visits every 16-bit code. The odd RGB rows
        // cross word boundaries, including the final halfword of the image.
        let sweep = wideHistogramInput(format)
        for settings in [ImageHistogramOptions{}, {region: {-4, -2, 12.4, 17.9}, thresholds: {0.5, 0.5}},
                         {region: {2.1, 3.5, 48, 49.75}, thresholds: {0.25, 0.75}}]
        {
            let actual = try runWideHistogram(ref sweep, settings, device, hardware)
            let native = sweep.histogram(settings)
            assertHistogramsMatch(ref actual, ref native)
        }

        let thresholds = ClippingThresholds{0.25, 0.75}
        var actual = ImageHistogram.create(format, thresholds)
        var native = ImageHistogram.create(format, thresholds)
        for region in [Math.Rectangle{}, {0.6, 0.3, 5, 8}, {-2, -3, 8, 11}, Empty]
        {
            Swag.require(native.add(ref source, region))
            if let adapter = hardware
            {
                let added = try actual.add(ref source, region, .Gpu, adapter)
                Swag.require(added.completed and added.placement == .Gpu)
            }
            else
            {
                let addition = try runWideHistogram(ref source, {region: region, thresholds: thresholds}, device, null)
                try actual.mergeIntegerHistogram(ref addition)
            }
            assertHistogramsMatch(ref actual, ref native)
        }
    }

    if supportsWideColorHistogram(device)
    {
        try verifyWideHistogramClips(device, hardware)
    }
}

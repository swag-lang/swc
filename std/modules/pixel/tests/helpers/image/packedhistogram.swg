#global #[Swag.StrictSafety]
#global private

using Core

private func packedHistogramInput(format: PixelFormat)->Image
{
    if format == .RGB8 or format == .BGR8
    {
        let rgba = histogramTieInput(.RGBA8)
        return rgba.convertedTo(format).cropped(0, 0, 57, 59)
    }

    let bits = format.bitDepth()
    let dimension = bits == 8 ? 17 : 257
    var image = Image.create(dimension, dimension, format)
    let samples = cast(u32, dimension * dimension)
    let channels = cast(u32, format.channels())
    let data = image.pixels.toSlice()
    for pixel in samples
    {
        for channel in channels
        {
            let at = pixel * channels + channel
            let sample = pixel * 17 + channel * 1847
            if bits == 8
            {
                data[at] = cast #wrap(u8, sample)
            }
            else
            {
                Slice.storeAt(data, at * 2, cast #wrap(u16, sample))
            }
        }
    }

    return image
}

internal func verifyPackedHistogram(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
    where waits
{
    for format in [PixelFormat.RGB8, .BGR8, .Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16]
    {
        let input = packedHistogramInput(format)
        for settings in ByteHistogramTestOptions
        {
            let native = input.histogram(settings)
            var actual: ImageHistogram
            if let adapter = hardware
            {
                let accelerated = try input.histogram(settings, .Gpu, adapter)
                Swag.require(accelerated.placement == .Gpu)
                actual = accelerated.histogram
            }
            else
            {
                actual = try input.packedHistogramGpu(settings, device)
            }
            assertHistogramsMatch(ref actual, ref native)
        }

        let thresholds = ClippingThresholds{0.25, 0.75}
        var actual = ImageHistogram.create(format, thresholds)
        var native = ImageHistogram.create(format, thresholds)
        for region in [Math.Rectangle{}, {0.6, 0.3, 5, 8}, {-2, -3, 8, 11}, {9999, 9999, 17, 200}]
        {
            if let adapter = hardware
            {
                let added = try actual.add(ref input, region, .Gpu, adapter)
                Swag.require(added.completed and added.placement == .Gpu)
            }
            else
            {
                let addition = try input.packedHistogramGpu({region: region, thresholds: thresholds}, device)
                try actual.mergeIntegerHistogram(ref addition)
            }
            Swag.require(native.add(ref input, region))
        }
        assertHistogramsMatch(ref actual, ref native)
    }
}

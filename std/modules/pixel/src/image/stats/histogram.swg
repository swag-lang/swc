#global #[Swag.StrictSafety]
#global public

using Core

// Names a channel that [[Pixel.ImageHistogram]] counts.
enum ImageChannel
{
    Red
    Green
    Blue
    Alpha
    Luminance     // Rec. 709 weighting of the stored color samples: `0.2126 * r + 0.7152 * g + 0.0722 * b`.
}

// States which samples count as clipped, on the nominal scale from zero to one.
//
// A color pixel is clipped to white when any of its color channels reaches
// [[Pixel.ClippingThresholds.highlight]], since one saturated channel already lost its detail.
// It is clipped to black when every color channel stays at or below
// [[Pixel.ClippingThresholds.shadow]], since a pure color holds channels at zero by nature.
struct ClippingThresholds
{
    public
    {
        shadow:    f32 = 0     // Largest value counted as clipped to black.
        highlight: f32 = 1     // Smallest value counted as clipped to white.
    }
}

// Selects the pixels and clipping thresholds of an [[Pixel.ImageHistogram]].
struct ImageHistogramOptions
{
    public
    {
        region:     Math.Rectangle         // Pixels to count, from the top-left corner; empty for the whole image.
        thresholds: ClippingThresholds     // Samples counted as clipped.
    }
}

// Distribution of the samples of one channel.
//
// The bins divide the range of the owning [[Pixel.ImageHistogram]] evenly. The first bin is
// centered on its minimum and the last one on its maximum.
struct ImageChannelHistogram
{
    public
    {
        bins:       Array!{u64}     // Samples in each bin; empty when the image does not store the channel.
        count:      u64             // Finite samples counted.
        minimum:    f32             // Smallest sample.
        maximum:    f32             // Largest sample.
        mean:       f32             // Average sample.
        shadows:    u64             // Samples at or below the shadow threshold.
        highlights: u64             // Samples at or above the highlight threshold.
    }
}

// Counts the samples of an image by value, channel by channel.
//
// Integer samples have one bin for each value they can store: 256 bins for 8-bit channels and
// 65536 for 16-bit channels, so no precision is lost. Floating-point samples share 65536 bins
// between [[Pixel.ImageHistogram.minimum]] and [[Pixel.ImageHistogram.maximum]]. Colors are read
// with straight alpha, and a grayscale image fills [[Pixel.ImageChannel.Luminance]] alone.
//
// ```swag
// let histogram = image.histogram()
// let red       = histogram.channel(.Red)
// Console.print(red.mean, " ", red.highlights, "\n")
// ```
//
// Use [[Pixel.ImageHistogram.create]] and [[Pixel.ImageHistogram.add]] to count an image too
// large to hold in memory, one region at a time.
struct ImageHistogram
{
    public readonly
    {
        channels:        [5] ImageChannelHistogram     // Distributions, indexed by [[Pixel.ImageChannel]].
        thresholds:      ClippingThresholds            // Clipping thresholds in force.
        pixelFormat:     PixelFormat                   // Storage format of the counted pixels.
        minimum:         f32                           // Value of the first bin.
        maximum:         f32 = 1                       // Value of the last bin.
        pixelCount:      u64                           // Pixels counted.
        shadowPixels:    u64                           // Pixels clipped to black.
        highlightPixels: u64                           // Pixels clipped to white.
        nonFinitePixels: u64                           // Pixels with an infinite or undefined sample, which no bin counts.
    }
}

// Slack that keeps a threshold on the integer level it names once both are converted to `f32`.
// It is far below the distance between two 16-bit levels.
private const ThresholdTolerance = 1.0e-6

internal impl ClippingThresholds
{
    mtd const shadowLimit()->f64 => .shadow + ThresholdTolerance
    mtd const highlightLimit()->f64 => .highlight - ThresholdTolerance

    #[Swag.Inline]
    mtd const isShadow(value: f32)->bool => value <= .shadowLimit()

    #[Swag.Inline]
    mtd const isHighlight(value: f32)->bool => value >= .highlightLimit()

    #[Swag.Inline]
    mtd const isShadowColor(value: PixelValue)->bool => .isShadow(value.r) and .isShadow(value.g) and .isShadow(value.b)

    #[Swag.Inline]
    mtd const isHighlightColor(value: PixelValue)->bool => .isHighlight(value.r) or .isHighlight(value.g) or .isHighlight(value.b)
}

#[Swag.Inline]
internal func pixelLuminance(value: PixelValue)->f32 => value.r * 0.2126 + value.g * 0.7152 + value.b * 0.0722

// Clips `region` to `image` in whole pixels; an empty region stands for the whole image.
internal func countedRegion(image: *const Image, region: Math.Rectangle)->struct { x, y, width, height: s32 }
{
    if region.isEmpty()
    {
        return {0, 0, image.width, image.height}
    }

    let left   = cast(s32, Math.clamp(Math.floor(region.x), 0, cast(f32, image.width)))
    let top    = cast(s32, Math.clamp(Math.floor(region.y), 0, cast(f32, image.height)))
    let right  = cast(s32, Math.clamp(Math.ceil(region.right()), 0, cast(f32, image.width)))
    let bottom = cast(s32, Math.clamp(Math.ceil(region.bottom()), 0, cast(f32, image.height)))
    return {left, top, Math.max(right - left, 0), Math.max(bottom - top, 0)}
}

#[Swag.Inline]
internal func histogramBinPosition(value, minimum, scale, lastBin: f32)->f32
{
    // Round using the native float addition before truncating to an index.
    return Math.clamp((value - minimum) * scale + 0.5, 0, lastBin)
}

#[Swag.Inline]
internal func histogramSampleIndex(value, minimum, scale, lastBin: f32)->u64
    => cast(u64, histogramBinPosition(value, minimum, scale, lastBin))

private impl ImageHistogram
{
    #[Swag.Inline]
    mtd countSample(channel: ImageChannel, value: f32, scale: f32, isFloat: bool)
    {
        let target = ref .channels[cast(u32, channel)]
        let index  = histogramSampleIndex(value, .minimum, scale, cast(f32, target.bins.count - 1))
        target.bins[index] += 1

        // The bins of an integer channel hold every value exactly, so its readings follow from them.
        if isFloat
        {
            target.minimum = target.count ? Math.min(target.minimum, value) : value
            target.maximum = target.count ? Math.max(target.maximum, value) : value
            if .thresholds.isShadow(value)
            {
                target.shadows += 1
            }

            if .thresholds.isHighlight(value)
            {
                target.highlights += 1
            }
        }

        target.count += 1
    }

    // Derives the readings of every channel from its bins.
    internal mtd summarize()
    {
        let isFloat = .pixelFormat.isFloat()
        for ref channel in .channels where channel.count != 0
        {
            let step  = cast(f64, .maximum - .minimum) / cast(f64, channel.bins.count - 1)
            var total: f64
            var first = true
            if not isFloat
            {
                channel.shadows    = 0
                channel.highlights = 0
            }

            for count, index in channel.bins where count != 0
            {
                let value = cast(f64, .minimum) + cast(f64, index) * step
                total += value * cast(f64, count)
                if isFloat
                {
                    continue
                }

                let level = cast(f32, value)
                if first
                {
                    channel.minimum = level
                    first = false
                }

                channel.maximum = level
                if .thresholds.isShadow(level)
                {
                    channel.shadows += count
                }

                if .thresholds.isHighlight(level)
                {
                    channel.highlights += count
                }
            }

            channel.mean = cast(f32, total / cast(f64, channel.count))
        }
    }
}

impl ImageHistogram
{
    // Creates an empty histogram for pixels stored as `pixelFormat`, which must be packed.
    //
    // `minimum` and `maximum` bound the bins of a floating-point format; use
    // [[Pixel.Image.sampleRange]] to learn them. Integer formats always span zero to one.
    func create(pixelFormat: PixelFormat, thresholds: ClippingThresholds = {}, minimum: f32 = 0, maximum: f32 = 1)->ImageHistogram
    {
        Swag.assert(pixelFormat.isPacked(), "a planar format has no histogram")
        var result: #returntype
        result.pixelFormat = pixelFormat
        result.thresholds  = thresholds
        if pixelFormat.isFloat() and maximum > minimum
        {
            result.minimum = minimum
            result.maximum = maximum
        }

        let binCount = pixelFormat.bitDepth() == 8 ? 256_u64 : 65536
        let gray     = pixelFormat.isGrayscale()
        for ref channel, index in result.channels
        {
            let isAlpha = index == cast(u32, ImageChannel.Alpha)
            let isColor = index < cast(u32, ImageChannel.Alpha)
            if (isColor and gray) or (isAlpha and not pixelFormat.hasAlpha())
            {
                continue
            }

            channel.bins.resize(binCount)
            Slice.clear(channel.bins.toSlice())
        }

        return result
    }

    // Counts the pixels of `region` in `image`, or the whole image when the region is empty.
    //
    // `image` must have the format the histogram was created for. Successive calls accumulate.
    // Returns false when the current task was cancelled before the last row; the histogram then
    // holds the rows counted so far.
    mtd add(image: *const Image, region: Math.Rectangle = {})->bool
    {
        Swag.assert(image.isValid() and image.pixelFormat == .pixelFormat, "the image does not match the histogram")
        let area     = countedRegion(image, region)
        let isFloat  = .pixelFormat.isFloat()
        let gray     = .pixelFormat.isGrayscale()
        let hasAlpha = .pixelFormat.hasAlpha()
        let format   = .pixelFormat
        let mode     = image.alphaMode
        let bytes    = cast(u64, image.bytesPerPixel)
        let scale    = cast(f32, .channels[cast(u32, ImageChannel.Luminance)].bins.count - 1) / (.maximum - .minimum)
        var finished = true
        for row in area.height
        {
            if Swag.isCancelled()
            {
                finished = false
                break
            }

            let stored = cast(u64, image.height - 1 - (area.y + row))
            let source = image.pixels.toSlice()[stored * cast(u64, image.rowStride) + cast(u64, area.x) * bytes to][until cast(u64, area.width) * bytes]
            for column in cast(u64, area.width)
            {
                let value = readLogicalPixelValue(source[column * bytes to][until bytes], format, mode)
                if isFloat and
                   not (Math.isFinite(value.r) and
                        Math.isFinite(value.g) and
                        Math.isFinite(value.b) and
                        Math.isFinite(value.a))
                {
                    .nonFinitePixels += 1
                    continue
                }

                if not gray
                {
                    .countSample(.Red, value.r, scale, isFloat)
                    .countSample(.Green, value.g, scale, isFloat)
                    .countSample(.Blue, value.b, scale, isFloat)
                }

                if hasAlpha
                {
                    .countSample(.Alpha, value.a, scale, isFloat)
                }

                .countSample(.Luminance, gray ? value.r : pixelLuminance(value), scale, isFloat)
                if .thresholds.isHighlightColor(value)
                {
                    .highlightPixels += 1
                }
                else if .thresholds.isShadowColor(value)
                {
                    .shadowPixels += 1
                }
            }

            .pixelCount += cast(u64, area.width)
        }

        .summarize()
        return finished
    }

    // Returns the distribution of `channel`, empty when the image does not store it.
    mtd const channel(channel: ImageChannel)->*const ImageChannelHistogram => ref .channels[cast(u32, channel)]

    // Reports whether the image stores `channel`.
    mtd const hasChannel(channel: ImageChannel)->bool => not .channels[cast(u32, channel)].bins.isEmpty()
}

impl Image
{
    // Returns the smallest and largest finite samples of the pixels in `region`, alpha included.
    //
    // An empty region stands for the whole image. The result always contains zero and one, so a
    // histogram built on it keeps the nominal scale in view. Returns zero and one at once for an
    // integer format, whose samples cannot leave them.
    mtd const sampleRange(region: Math.Rectangle = {})->struct {minimum, maximum: f32}
    {
        var result: #returntype = {0, 1}
        if not .isValid() or not .pixelFormat.isFloat()
        {
            return result
        }

        let area  = countedRegion(me, region)
        let bytes = cast(u64, .bytesPerPixel)
        for row in area.height
        {
            if Swag.isCancelled()
            {
                break
            }

            let stored = cast(u64, .height - 1 - (area.y + row))
            let source = .pixels.toSlice()[stored * cast(u64, .rowStride) + cast(u64, area.x) * bytes to][until cast(u64, area.width) * bytes]
            for column in cast(u64, area.width)
            {
                let value   = readLogicalPixelValue(source[column * bytes to][until bytes], .pixelFormat, .alphaMode)
                let samples = [value.r, value.g, value.b, value.a]
                for sample in samples where Math.isFinite(sample)
                {
                    result.minimum = Math.min(result.minimum, sample)
                    result.maximum = Math.max(result.maximum, sample)
                }
            }
        }

        return result
    }

    // Counts the samples of the image by value.
    //
    // The scan stops early when the current task is cancelled; compare
    // [[Pixel.ImageHistogram.pixelCount]] with the size of the region to recognize a partial result.
    mtd const histogram(options: ImageHistogramOptions = {})->ImageHistogram
    {
        Swag.assert(.isValid(), "image is invalid")
        let samples = .sampleRange(options.region)
        var result: #returntype = ImageHistogram.create(.pixelFormat, options.thresholds, samples.minimum, samples.maximum)
        discard result.add(me, options.region)
        return result
    }
}

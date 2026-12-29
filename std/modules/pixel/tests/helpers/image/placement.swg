#global #[Swag.StrictSafety]
#global internal

using Core

func assertExpandedStorage(actual, reference: *const Image)
{
    Swag.require(actual.width == reference.width and actual.height == reference.height)
    Swag.require(actual.isValid())
    Swag.require(actual.rowStride == reference.rowStride and actual.pixelFormat == reference.pixelFormat)
    Swag.require(actual.alphaMode == reference.alphaMode and actual.colorEncoding == reference.colorEncoding)
    Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
}

func colorTableInput(format: PixelFormat)->Image
{
    var image = Image.create(17, 17, format)
    for i in image.pixels.count / 4
    {
        let index = 4 * i
        image.pixels[index]     = cast #wrap(u8, 151 * i + 37)
        image.pixels[index + 1] = cast #wrap(u8, 191 * i + 77)
        image.pixels[index + 2] = cast #wrap(u8, 229 * i + 93)
        image.pixels[index + 3] = cast #wrap(u8, 177 * i + 53)
    }
    return image
}

const ByteHistogramTestOptions: [4] ImageHistogramOptions =
[
    {},
    {region: {2.1, 3.5, 48, 49.75}, thresholds: {64.0 / 255.0, 191.0 / 255.0}},
    {region: {-9, -5, 12, 16}, thresholds: {0.5, 0.5}},
    {region: {129, 691, 8, 9}},
]

func histogramTieInput(format: PixelFormat)->Image
{
    var image = Image.create(57, 60, format)
    image.fill(Color.fromArgb(255_u8, 255_u8, 255_u8, 255_u8))
    var pixel: u64
    for red in 256_u32
    {
        for green in 256_u32
        {
            let blue = ((7500 - (1063 * red + 3576 * green) % 5000) * 3241) % 5000
            if blue >= 256
            {
                continue
            }

            let offset = pixel * 4
            image.pixels[offset]     = cast(u8, format == .RGBA8 ? red : blue)
            image.pixels[offset + 1] = cast(u8, green)
            image.pixels[offset + 2] = cast(u8, format == .RGBA8 ? blue : red)
            image.pixels[offset + 3] = cast #wrap(u8, pixel)
            pixel += 1
        }
    }

    Swag.require(pixel == 3368)
    return image
}

func assertHistogramsMatch(actual, reference: *const ImageHistogram)
{
    Swag.require(actual.pixelFormat == reference.pixelFormat and actual.pixelCount == reference.pixelCount)
    Swag.require(actual.shadowPixels == reference.shadowPixels and actual.highlightPixels == reference.highlightPixels)
    Swag.require(actual.nonFinitePixels == reference.nonFinitePixels)
    for channel, index in reference.channels
    {
        let compared = ref actual.channels[index]
        Swag.require(Slice.equals(channel.bins.toSlice(), compared.bins.toSlice()))
        Swag.require(channel.count == compared.count and channel.mean == compared.mean)
        Swag.require(channel.minimum == compared.minimum and channel.maximum == compared.maximum)
        Swag.require(channel.shadows == compared.shadows and channel.highlights == compared.highlights)
    }
}

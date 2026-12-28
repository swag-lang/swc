#global internal

using Core

const InvertFloatFormats = [PixelFormat.GrayF16, .GrayAlphaF16, .RGBF16, .RGBAF16,
                           .GrayF32, .GrayAlphaF32, .RGBF32, .RGBAF32]

func floatingInvertTestImage(format: PixelFormat, mode: AlphaMode, width, height: s32)->Image
{
    const Samples: [14] f32 = [cast #bit(f32, 0x80000000_u32), 0.0, cast #bit(f32, 1_u32),
                              cast #bit(f32, 0x007FFFFF_u32), cast #bit(f32, 0x00800000_u32),
                              1.0 / 16777216.0, 1.0 / 16384.0, 0.00048828125, 0.125,
                              0.49975586, 0.5, 0.50048828, 0.99951172, 1.0]
    var image = Image.create(width, height, format, alphaMode: mode)
    image.setColorEncoding(.Linear)
    image.metadata.add({signature: 31_u32})
    let bytes = image.pixels.toSlice()
    let sampleBytes = cast(u64, format.bitDepth() / 8)
    let channels = cast(u64, format.channels())
    let colorChannels = channels - (format.hasAlpha() ? 1_u64 : 0_u64)
    for i in cast(u64, width) * cast(u64, height)
    {
        let alpha = Samples[(i * 3 / 2) % Samples.count]
        for channel in channels
        {
            var value = Samples[(i + 5 * channel) % Samples.count]
            if channel == colorChannels
            {
                value = alpha
            }
            else if mode == .Premultiplied
            {
                value *= alpha
            }

            let at = (i * channels + channel) * sampleBytes
            if sampleBytes == 2
            {
                Slice.storeAt(bytes, at, floatToHalf(value))
            }
            else
            {
                Slice.storeAt(bytes, at, value)
            }
        }
    }

    return image
}

func assertFloatInversionsMatch(actual, reference, input: *const Image)
{
    Swag.require(actual.width == input.width and actual.height == input.height)
    Swag.require(actual.pixelFormat == input.pixelFormat and actual.alphaMode == input.alphaMode)
    Swag.require(actual.colorEncoding == input.colorEncoding and actual.metadata.count == input.metadata.count)
    if actual.metadata.count
    {
        Swag.require(actual.metadata[0].signature == input.metadata[0].signature)
    }

    let format = actual.pixelFormat
    let sampleBytes = cast(u64, format.bitDepth() / 8)
    let channels = cast(u64, format.channels())
    let resultBytes = actual.pixels.toSlice()
    let referenceBytes = reference.pixels.toSlice()
    let sourceBytes = input.pixels.toSlice()
    for i in actual.byteCount / sampleBytes
    {
        let at = i * sampleBytes
        let isAlpha = format.hasAlpha() and i % channels == channels - 1
        if sampleBytes == 2
        {
            let result = Slice.loadAt!{u16}(resultBytes, at)
            let expected = Slice.loadAt!{u16}(referenceBytes, at)
            if isAlpha
            {
                Swag.require(result == Slice.loadAt!{u16}(sourceBytes, at))
            }
            else
            {
                Swag.require(halfToFloat(result) >= 0 and halfToFloat(expected) >= 0)
                let delta = cast(s32, result & 0x7FFF) - cast(s32, expected & 0x7FFF)
                Swag.require(Math.abs(delta) <= 1)
            }
        }
        else
        {
            let result = Slice.loadAt!{f32}(resultBytes, at)
            if isAlpha
            {
                Swag.require(cast #bit(u32, result) == Slice.loadAt!{u32}(sourceBytes, at))
            }
            else
            {
                let expected = Slice.loadAt!{f32}(referenceBytes, at)
                Swag.require(Math.abs(result - expected) <= 1e-6)
            }
        }
    }
}

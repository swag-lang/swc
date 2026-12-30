#global #[Swag.StrictSafety]
using Swag, Core

private const Width  = 53
private const Height = 7

private func createPattern(format: PixelFormat, alphaMode = AlphaMode.Straight)->Image
{
    var result  = Image.create(Width, Height, format, alphaMode: alphaMode)
    let samples = cast(u64, Width * Height * format.channels())
    let bytes   = result.pixels.toSlice()
    for i in samples
    {
        // Runs and varied values exercise every encoder path; floats stay finite and signed.
        let value = i % 40 < 12 ? 9_u64 : (i * 7919) & 0xFFFF
        if format.bitDepth() == 32
        {
            pixelValues!{f32}(bytes)[i] = cast(f32, value) / 1024 - 20
        }
        else if format.bitDepth() == 16
        {
            pixelValues!{u16}(bytes)[i] = cast(u16, format.isFloat() ? value & 0x7BFF : value)
        }
        else
        {
            bytes[i] = cast(u8, (value & 255))
        }
    }

    return result
}

private func encodeTiff(image: Image, compression: Tiff.Compression)->Array!{u8}
{
    var options: Tiff.EncodeOptions
    options.compression = compression
    return expect image.encodeToBytes("memory.tiff", options)
}

private func decodeEncoded(bytes: [..] const u8)->Image fail
{
    var decoder: Tiff.Decoder
    let codec:   IImageDecoder = ref decoder
    return try codec.decode(bytes, {})
}

private func requireSameSamples(actual, expected: Image)
{
    Swag.require(actual.width == expected.width and actual.height == expected.height)
    for i in cast(u64, Width * Height)
    {
        let left  = readPixelValue(actual.pixels.toSlice()[i * actual.bytesPerPixel to], actual.pixelFormat)
        let right = readPixelValue(expected.pixels.toSlice()[i * expected.bytesPerPixel to], expected.pixelFormat)
        Swag.require(left.r == right.r and left.g == right.g and left.b == right.b and left.a == right.a)
    }
}

// Every packed depth and channel count survives each compression with its predictor.
#test
{
    const Formats = [
        PixelFormat.Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16, .GrayF16, .GrayAlphaF16, .GrayF32, .GrayAlphaF32,
        .RGB8, .RGBA8, .RGB16, .RGBA16, .RGBF16, .RGBAF16, .RGBF32, .RGBAF32]

    for format in Formats
    {
        let source = createPattern(format)
        for compression in Tiff.Compression
        {
            let bytes   = encodeTiff(source, compression)
            let decoded = expect decodeEncoded(bytes.toSlice())
            requireSameSamples(decoded, source)
        }
    }
}

// The color profile keeps its bytes, also when premultiplied samples become straight.
#test
{
    var source  = createPattern(.RGBA16, .Premultiplied)
    var profile = ImageMetadata{signature: 0}
    for one in "ICC"
    {
        profile.tag.add(one)
    }

    for i in 201
    {
        profile.value.add(cast(u8, i))
    }

    source.metadata.add(profile)

    let bytes   = encodeTiff(source, .Deflate)
    let decoded = expect decodeEncoded(bytes.toSlice())
    Swag.require(decoded.alphaMode == .Straight)
    requireSameSamples(decoded, source.convertedAlphaTo(.Straight))

    Swag.require(decoded.metadata.count == 1 and decoded.metadata[0].isTag("ICC"))
    Swag.require(decoded.metadata[0].value.toSlice() == profile.value.toSlice())
}

// A strip compressed in fragments keeps its samples and does not depend on the number of workers.
#test
{
    let workers = Swag.workerCount()
    defer Swag.setWorkerCount(workers)

    var image = Image.create(911, 603, .RGB8)
    var state = 3_u32
    for i in image.pixels.count
    {
        state = state * #wrap 1_664_525_u32 + #wrap 1_013_904_223_u32
        image.pixels[i] = cast(u8, ((i / 113) + (state >> 29)) & 255)
    }

    Swag.setWorkerCount(2)
    let first   = encodeTiff(image, .Deflate)
    let decoded = expect decodeEncoded(first.toSlice())
    Swag.require(Slice.equals(decoded.convertedTo(.RGB8).pixels.toSlice(), image.pixels.toSlice()))

    Swag.setWorkerCount(4)
    let second = encodeTiff(image, .Deflate)
    Swag.require(Slice.equals(first.toSlice(), second.toSlice()))

    Swag.setWorkerCount(1)
    let serial = encodeTiff(image, .Deflate)
    Swag.require(Slice.equals((expect decodeEncoded(serial.toSlice())).convertedTo(.RGB8).pixels.toSlice(), image.pixels.toSlice()))
}

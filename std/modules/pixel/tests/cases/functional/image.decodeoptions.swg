#global #[Swag.StrictSafety]
#global private

using Swag, Core.Errors, Core

#test
{
    var options: DecodeOptions
    options.maxPixels       = 0
    options.maxDecodedBytes = 24
    expect options.checkImage(2, 3, .RGBA8)
    options.maxDecodedBytes = 23
    requireError(try options.checkImage(2, 3, .RGBA8), UnsupportedFormatError)

    // The pixel count fits u64, but multiplying it by sixteen bytes would wrap to zero.
    requireError(try options.checkImage(1 << 30, 1 << 30, .RGBAF32), UnsupportedFormatError)

    options.maxDecodedBytes = 0
    expect options.checkImage(1 << 30, 1 << 30, .RGBAF32)
}

// Planar byte limits account for both ceil-sized 4:2:0 chroma planes, including odd dimensions.
#test
{
    var options: DecodeOptions
    options.maxPixels = 0

    options.maxDecodedBytes = 2
    requireError(try options.checkImage(1, 1, .Yuv420), UnsupportedFormatError)
    options.maxDecodedBytes = 3
    expect options.checkImage(1, 1, .Yuv420)

    options.maxDecodedBytes = 16
    requireError(try options.checkImage(3, 3, .Yuv420), UnsupportedFormatError)
    options.maxDecodedBytes = 17
    expect options.checkImage(3, 3, .Yuv420)

    options.maxDecodedBytes = 26
    requireError(try options.checkImage(3, 3, .Yuv444), UnsupportedFormatError)
    options.maxDecodedBytes = 27
    expect options.checkImage(3, 3, .Yuv444)

    options.maxDecodedBytes = 23
    requireError(try options.checkImage(2, 3, .RGBA8), UnsupportedFormatError)
    options.maxDecodedBytes = 24
    expect options.checkImage(2, 3, .RGBA8)

    options.maxDecodedBytes = Swag.U64.Max
    expect options.checkImage(Swag.S32.Max, Swag.S32.Max, .Yuv420)
}

#test
{
    var options: DecodeOptions
    for dimension in [0, -1]
    {
        requireError(try options.checkImage(dimension, 1, .RGBA8), InvalidFormatError)

        requireError(try options.checkImage(1, dimension, .RGBA8), InvalidFormatError)
    }

    options.maxFrames = 0
    expect options.checkFrameCount(0x7FFFFFFF)
    requireError(try options.checkFrameCount(0x80000000), UnsupportedFormatError)
}

#test
{
    requireError(try Image.decode("unused.png", null), InvalidFormatError)
}

// JPEG checks the SOF dimensions before it needs the start of the scan.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("sampling-thirds.jpg"))
    var scan  = bytes.count
    for i in bytes.count - 1
    {
        if bytes[i] == 0xFF and bytes[i + 1] == 0xDA
        {
            scan = i
            break
        }
    }

    Swag.require(scan < bytes.count)
    let prefix = bytes.toSlice()[until scan]
    let limits = [DecodeOptions{maxPixels: 1}, DecodeOptions{maxPixels: 0, maxDecodedBytes: 1}]
    for options in limits
    {
        requireError(try Image.decode("limited.jpg", prefix, options), UnsupportedFormatError)
    }
}

// PNG enforces limits itself, using the output format after palette transparency expansion.
#test
{
    let path   = getTestFixturePath("paletted.png")
    let pixels = 34 * 24
    let bytes  = pixels * 4
    let image  = expect Image.load(path, {maxPixels: pixels, maxDecodedBytes: bytes})
    Swag.require(image.pixels.count == bytes)

    requireError(try Image.load(path, {maxPixels: pixels - 1}), UnsupportedFormatError)
    requireError(try Image.load(path, {maxDecodedBytes: bytes - 1}), UnsupportedFormatError)
}

// These decoders enforce both limits in their full decode paths.
#test
{
    var source = Image.create(2, 3, .RGBA8)
    for i in source.byteCount
    {
        source.pixels[i] = cast(u8, i * 7)
    }

    for name in ["limits.dds", "limits.ktx2", "limits.qoi", "limits.tga"]
    {
        let encoded = expect source.encodeToBytes(name)
        let bytes   = encoded.toSlice()
        let image   = expect Image.decode(name, bytes, {maxPixels: 6, maxDecodedBytes: 24})
        Swag.require(image.width == 2 and image.height == 3 and image.byteCount == 24)

        for limits in [DecodeOptions{maxPixels: 5}, DecodeOptions{maxPixels: 0, maxDecodedBytes: 23}]
        {
            requireError(try Image.decode(name, bytes, limits), UnsupportedFormatError)
        }
    }
}

// Built-in image codecs check limits before allocating their pixel buffers.
#test
{
    for name in ["rgb.bmp", "test.gif", "imageset-pages-raw.tiff", "imageset-layers-0.psd", "blue-purple-pink.lossy.webp"]
    {
        let path = getTestFixturePath(name)
        let full = expect Image.load(path)
        Swag.require(full.isValid())
        for limits in [DecodeOptions{maxPixels: 1}, DecodeOptions{maxPixels: 0, maxDecodedBytes: 1}]
        {
            requireError(try Image.load(path, limits), UnsupportedFormatError)
        }
    }
}

// Decoding by signature alone takes no file name to probe for an extension.
#test
{
    let bytes = expect Core.File.readAllBytes(getTestFixturePath("paletted.png"))
    let image = expect Image.decode(bytes.toSlice())
    Swag.require(image.width > 0 and image.height > 0)
}

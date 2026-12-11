#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core.Errors

#test
{
    var options: DecodeOptions
    options.maxPixels       = 0
    options.maxDecodedBytes = 24
    expect options.checkImage(2, 3, .RGBA8)
    options.maxDecodedBytes = 23
    var tooLargeOutcome: Swag.Error
    discard catch options.checkImage(2, 3, .RGBA8) into tooLargeOutcome
    let tooLarge = tooLargeOutcome.value()
    Swag.require((tooLarge is UnsupportedFormatError))

    // The pixel count fits u64, but multiplying it by sixteen bytes would wrap to zero.
    var overflowOutcome: Swag.Error
    discard catch options.checkImage(1 << 30, 1 << 30, .RGBAF32) into overflowOutcome
    let overflow = overflowOutcome.value()
    Swag.require((overflow is UnsupportedFormatError))

    options.maxDecodedBytes = 0
    expect options.checkImage(1 << 30, 1 << 30, .RGBAF32)
}

// Planar byte limits account for both ceil-sized 4:2:0 chroma planes, including odd dimensions.
#test
{
    var options: DecodeOptions
    options.maxPixels = 0

    options.maxDecodedBytes = 2
    var tooSmall420Outcome: Swag.Error
    discard catch options.checkImage(1, 1, .Yuv420) into tooSmall420Outcome
    Swag.require((tooSmall420Outcome.value() is UnsupportedFormatError))
    options.maxDecodedBytes = 3
    expect options.checkImage(1, 1, .Yuv420)

    options.maxDecodedBytes = 16
    var odd420Outcome: Swag.Error
    discard catch options.checkImage(3, 3, .Yuv420) into odd420Outcome
    Swag.require((odd420Outcome.value() is UnsupportedFormatError))
    options.maxDecodedBytes = 17
    expect options.checkImage(3, 3, .Yuv420)

    options.maxDecodedBytes = 26
    var yuv444Outcome: Swag.Error
    discard catch options.checkImage(3, 3, .Yuv444) into yuv444Outcome
    Swag.require((yuv444Outcome.value() is UnsupportedFormatError))
    options.maxDecodedBytes = 27
    expect options.checkImage(3, 3, .Yuv444)

    options.maxDecodedBytes = 23
    var packedOutcome: Swag.Error
    discard catch options.checkImage(2, 3, .RGBA8) into packedOutcome
    Swag.require((packedOutcome.value() is UnsupportedFormatError))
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
        var widthError: Swag.Error
        discard catch options.checkImage(dimension, 1, .RGBA8) into widthError
        Swag.require((widthError.value() is InvalidFormatError))

        var heightError: Swag.Error
        discard catch options.checkImage(1, dimension, .RGBA8) into heightError
        Swag.require((heightError.value() is InvalidFormatError))
    }

    options.maxFrames = 0
    expect options.checkFrameCount(0x7FFFFFFF)
    var frameCountError: Swag.Error
    discard catch options.checkFrameCount(0x80000000) into frameCountError
    Swag.require((frameCountError.value() is UnsupportedFormatError))
}

#test
{
    var errorOutcome: Swag.Error
    discard catch Image.decode("unused.png", null) into errorOutcome
    Swag.require((errorOutcome.value() is InvalidFormatError))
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
        var errorOutcome: Swag.Error
        catch { discard try Image.decode("limited.jpg", prefix, options) } into errorOutcome
        Swag.require(errorOutcome.value() is UnsupportedFormatError)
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

    var pixelError: Swag.Error
    discard catch Image.load(path, {maxPixels: pixels - 1}) into pixelError
    Swag.require((pixelError.value() is UnsupportedFormatError))
    var byteError: Swag.Error
    discard catch Image.load(path, {maxDecodedBytes: bytes - 1}) into byteError
    Swag.require((byteError.value() is UnsupportedFormatError))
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
            var outcome: Swag.Error
            discard catch Image.decode(name, bytes, limits) into outcome
            Swag.require(outcome.value() is UnsupportedFormatError)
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
            var outcome: Swag.Error
            discard catch Image.load(path, limits) into outcome
            Swag.require(outcome.value() is UnsupportedFormatError)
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

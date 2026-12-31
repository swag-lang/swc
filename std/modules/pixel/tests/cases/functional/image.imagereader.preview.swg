#global #[Swag.StrictSafety]
using Swag, Core, Core.Errors

#test
{
    var bytes = expect File.readAllBytes(getTestFixturePath("h2v1.jpg"))
    bytes.reserve(bytes.count * 3)
    let capacity = bytes.capacity
    var reader = expect ImageReader.decodeOwned("", #move bytes)
    Swag.require(reader.bytes.capacity == capacity)
    let preview = expect reader.readPreview(0, 165)
    Swag.require(preview.decodeKind == .NativeReduced and preview.image.width == 165)
    reader.close()
    var limited = expect File.readAllBytes(getTestFixturePath("h2v1.jpg"))
    let size = limited.count
    limited.reserve(size * 2)
    requireError(try ImageReader.decodeOwned("", #move limited, {maxRetainedBytes: size}), UnsupportedFormatError)
}

// JPEG previews expose quarter/eighth reduced decoding directly and through ImageReader.
#test
{
    let bytes = expect File.readAllBytes(getTestFixturePath("h2v1.jpg"))
    let full  = expect Image.decode("h2v1.jpg", bytes.toSlice())
    for factor in [4_u32, 8]
    {
        let preview = expect Jpg.decodePreview(bytes.toSlice(), factor)
        let scale   = cast(s32, factor)
        Swag.require(preview.width == (full.width + scale - 1) / scale)
        Swag.require(preview.height == (full.height + scale - 1) / scale)
        Swag.require(preview.pixelFormat == .BGR8 and preview.isValid())
    }

    requireError(try Jpg.decodePreview(bytes.toSlice(), 2), InvalidFormatError)

    let progressiveBytes = expect File.readAllBytes(getTestFixturePath("restart-progressive.jpg"))
    requireError(try Jpg.decodePreview(progressiveBytes.toSlice(), 4), UnsupportedFormatError)

    var reader = expect ImageReader.decode("h2v1.jpg", bytes.toSlice())
    let native = expect reader.readPreview(0, 165)
    Swag.require(native.decodeKind == .NativeReduced)
    Swag.require(native.image.width == 165 and native.image.height == 111)
    Swag.require(native.image.metadata.count == full.metadata.count)

    var progressive = expect ImageReader.load(getTestFixturePath("restart-progressive.jpg"))
    let fallback    = expect progressive.readPreview(0, 1)
    var expected    = expect progressive.read(0)
    expected.fitInside(1, 1)
    Swag.require(fallback.decodeKind == .FullDecodeFallback)
    Swag.require(fallback.image.width == expected.width and fallback.image.height == expected.height)
    Swag.require(Slice.equals(fallback.image.pixels.toSlice(), expected.pixels.toSlice()))
}

// Uncompressed BMP previews sample their rows directly through the native region path.
#test
{
    var reader = expect ImageReader.load(getTestFixturePath("rgb.bmp"))
    Swag.require(reader.canReadRegion(0))
    let preview = expect reader.readPreview(0, 165)
    let region  = expect reader.readRegion(0, 0, 0, 660, 441, 4)
    Swag.require(preview.decodeKind == .NativeReduced)
    Swag.require(preview.image.width == 165 and preview.image.height == 111)
    Swag.require(Slice.equals(preview.image.pixels.toSlice(), region.pixels.toSlice()))
}

// Uncompressed TIFF previews use sampled strips; compressed strips retain the full-decode fallback.
#test
{
    var source = Image.create(64, 40, .RGB8)
    for index in source.pixels.count
    {
        source.pixels[index] = cast(u8, (index * 17 + 3) & 255)
    }

    var encoded = expect source.encodeToBytes("preview.tiff")
    var reader  = expect ImageReader.decode("preview.tiff", encoded.toSlice())
    Swag.require(reader.canReadRegion(0))
    let preview = expect reader.readPreview(0, 16)
    let region  = expect reader.readRegion(0, 0, 0, 64, 40, 4)
    Swag.require(preview.decodeKind == .NativeReduced)
    Swag.require(preview.image.width == 16 and preview.image.height == 10)
    Swag.require(Slice.equals(preview.image.pixels.toSlice(), region.pixels.toSlice()))

    var encodeOptions: Tiff.EncodeOptions
    encodeOptions.compression = .Lzw
    encoded = expect source.encodeToBytes("preview.tiff", encodeOptions)
    var compressed = expect ImageReader.decode("preview.tiff", encoded.toSlice())
    Swag.require(not compressed.canReadRegion(0))
    let fallback = expect compressed.readPreview(0, 16)
    var full     = expect compressed.read(0)
    full.fitInside(16, 16)
    Swag.require(fallback.decodeKind == .FullDecodeFallback)
    Swag.require(Slice.equals(fallback.image.pixels.toSlice(), full.pixels.toSlice()))
}

// Static lossy VP8 WebP has a native reduced preview; lossless and animated inputs fall back.
#test
{
    var lossy  = expect ImageReader.load(getTestFixturePath("blue-purple-pink.lossy.webp"))
    let native = expect lossy.readPreview(0, 38)
    Swag.require(native.decodeKind == .NativeReduced)
    Swag.require(native.image.width == 38 and native.image.height == 25)

    var lossless = expect ImageReader.load(getTestFixturePath("color-cache.lossless.webp"))
    let fallback = expect lossless.readPreview(0, 1)
    var expected = expect lossless.read(0)
    expected.fitInside(1, 1)
    Swag.require(fallback.decodeKind == .FullDecodeFallback)
    Swag.require(fallback.image.width == expected.width and fallback.image.height == expected.height)
    Swag.require(Slice.equals(fallback.image.pixels.toSlice(), expected.pixels.toSlice()))

    var animation = expect ImageReader.load(getTestFixturePath("imageset-animation.webp"))
    var frame     = expect animation.read(1)
    let reduced   = expect animation.readPreview(1, 2)
    frame.fitInside(2, 2)
    Swag.require(reduced.decodeKind == .FullDecodeFallback)
    Swag.require(Slice.equals(reduced.image.pixels.toSlice(), frame.pixels.toSlice()))
}

// Noninterlaced RGBA8 PNG previews sample centre pixels while preserving metadata.
#test
{
    var source = Image.create(64, 40, .RGBA8)
    for y in source.height
    {
        for x in source.width
        {
            let pixel = source.pixels.toSlice()[cast(u64, y * source.rowStride + x * 4) until source.pixels.count]
            pixel[0] = cast(u8, (x * 3 + y * 7) & 255)
            pixel[1] = cast(u8, (x * 11 + y * 5) & 255)
            pixel[2] = cast(u8, (x * 13 + y * 17) & 255)
            pixel[3] = cast(u8, (x * 19 + y * 23) & 255)
        }
    }

    var metadata: ImageMetadata
    metadata.signature = 1
    metadata.tag       = "Exif"
    const ExifBytes: [26] u8 = ['I', 'I', 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0]
    metadata.value.add(ExifBytes)
    source.metadata.add(#move metadata)

    let encoded = expect source.encodeToBytes("preview.png")
    var reader  = expect ImageReader.decode("preview.png", encoded.toSlice())
    var full    = expect reader.read(0)
    let preview = expect reader.readPreview(0, 16)
    Swag.require(preview.decodeKind == .NativeReduced)
    Swag.require(preview.image.width == 16 and preview.image.height == 10)
    Swag.require(preview.image.metadata.count == 1)
    Swag.require(preview.image.metadata[0].isTag("Exif"))

    for y in preview.image.height
    {
        for x in preview.image.width
        {
            Swag.require(preview.image.pixelColor(x, y) == full.pixelColor(x * 4 + 2, y * 4 + 2))
        }
    }
}

// Unsupported PNG layouts fall back to a full decode followed by the requested resize.
#test
{
    var reader  = expect ImageReader.load(getTestFixturePath("paletted.png"))
    let preview = expect reader.readPreview(0, 1)
    var full    = expect reader.read(0)
    full.fitInside(1, 1)
    Swag.require(preview.decodeKind == .FullDecodeFallback)
    Swag.require(Slice.equals(preview.image.pixels.toSlice(), full.pixels.toSlice()))

    var noPixels = expect ImageReader.load(getTestFixturePath("h2v1.jpg"), {decodePixels: false})
    requireError(try noPixels.readPreview(0, 16), UnsupportedFormatError)

    requireError(try reader.readPreview(0, 0), InvalidFormatError)
}

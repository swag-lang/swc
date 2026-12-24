#global private

using Swag, Core, Core.Errors, Pixel

// Checks that no channel is further than `tolerance` from the picture libavif gives.
func checkPicture(name: string, format: PixelFormat, tolerance: s32)
{
    Avif.registerImageDecoder()
    let path      = videoFixturePath(Format.toString("%.avif", name).toString())
    let image     = expect Image.load(path)
    var reference = expect Image.load(videoFixturePath(Format.toString("%.png", name).toString()))
    Swag.require(image.pixelFormat == format)
    reference.convertTo(format)
    Swag.require(image.width == reference.width and image.height == reference.height)
    let rowSize = cast(u64, image.width * format.bitsPerPixel() / 8)
    for row in cast(u64, image.height)
    {
        for column in rowSize
        {
            let actual   = cast(s32, image.pixels[row * cast(u64, image.rowStride) + column])
            let expected = cast(s32, reference.pixels[row * cast(u64, reference.rowStride) + column])
            Swag.require(Math.abs(actual - expected) <= tolerance)
        }
    }

    let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
    Swag.require(probe.width == image.width and probe.height == image.height)
    Swag.require(probe.pixelFormat == format and not probe.pixels.count)
}

// Checks the picture against 8-bit planes another decoder gives, converted by the module.
func checkPlanes(name: string, width, height: s32, fullHeightChroma, studioRange: bool, matrix: YuvMatrix)
{
    Avif.registerImageDecoder()
    let image  = expect Image.load(videoFixturePath(Format.toString("%.avif", name).toString()))
    let planes = expect File.readAllBytes(videoFixturePath(Format.toString("%.yuv", name).toString()))
    var frame: PlanarFrame
    frame.resize(width, height, chromaShift: 1, fullHeightChroma: fullHeightChroma)
    frame.studioRange = studioRange
    frame.matrix      = matrix
    Swag.require(planes.count == frame.luma.count + 2 * frame.chromaB.count)
    Memory.copy(frame.luma.storage(), planes.storage(), frame.luma.count)
    Memory.copy(frame.chromaB.storage(), planes.storage() + frame.luma.count, frame.chromaB.count)
    Memory.copy(frame.chromaR.storage(), planes.storage() + frame.luma.count + frame.chromaB.count, frame.chromaR.count)
    var expected: Image
    frame.view().convertToRgb(ref expected)
    Swag.require(image.width == width and image.height == height and image.pixelFormat == .RGB8)
    Swag.require(Slice.equals(image.pixels.toSlice(), expected.pixels.toSlice()))
}

func decodeError(bytes: [..] const u8)->String
{
    var outcome: Swag.Error
    discard catch Image.decode("damaged.avif", bytes) into outcome
    return av1Failure(ref outcome)
}

// Transform-coded color in RGB without loss, and in full-resolution YUV of the High profile.
#test
{
    checkPicture("avif-libaom-lossless-rgb", .RGB8, tolerance: 0)
    checkPicture("avif-libaom-444-photo", .RGB8, tolerance: 1)
}

// The first picture has odd sizes, whose last chroma samples cover one pixel. The container turns
// and mirrors the second one.
#test
{
    checkPlanes("avif-libaom-420-odd", 131, 77, fullHeightChroma: false, studioRange: false, matrix: .Bt601)
    checkPicture("avif-libaom-420-odd", .RGB8, tolerance: 4)
    checkPicture("avif-libaom-transposed", .RGB8, tolerance: 1)
}

// Ten bits of limited range are rounded to eight.
#test
{
    checkPlanes("avif-libaom-422-10bit", 160, 120, fullHeightChroma: true, studioRange: true, matrix: .Bt709)
}

// Opacity is a monochrome item of its own.
#test
{
    checkPicture("avif-libaom-alpha", .RGBA8, tolerance: 1)
}

// Four coded items give one picture, whose size cuts the last ones.
#test
{
    checkPicture("avif-aomenc-grid", .RGB8, tolerance: 2)
}

// The container must agree with the coded sequence, and damaged items fail.
#test
{
    Avif.registerImageDecoder()
    let bytes     = expect File.readAllBytes(videoFixturePath("avif-libaom-444-photo.avif"))
    let container = expect Heif.openContainer(bytes.toSlice())
    var changed: Array!{u8}
    for property in container.properties
    {
        changed.clear()
        changed.add(bytes.toSlice())
        if property.kind == Heif.Av1ConfigId
        {
            changed[property.data + 2] = 0x40
            Swag.require(decodeError(changed.toSlice()) == "HEIF item's AV1 sequence does not match its configuration")
            changed[property.data + 1] = 0x40
            Swag.require(decodeError(changed.toSlice()) == "HEIF item uses an AV1 profile its configuration does not declare")
            changed[property.data] = 1
            Swag.require(decodeError(changed.toSlice()) == "AV1 configuration version is unsupported")
        }
        else if property.kind == Heif.ExtentsId
        {
            changed[property.data + 7] = 199
            Swag.require(decodeError(changed.toSlice()) == "HEIF item's AV1 geometry does not match its spatial extents")
        }
        else if property.kind == Heif.ColorId
        {
            changed[property.data + 7] = 16
            let image = expect Image.decode("photo.avif", changed.toSlice())
            Swag.require(image.pixelFormat == .RGBF16)
        }
    }

    // Damage in the coded picture either fails or changes samples, and the next picture is unaffected.
    let item = expect container.requireItem(container.primary)
    let data = item.extents[0].offset
    for index in 200_u64
    {
        changed.clear()
        changed.add(bytes.toSlice())
        changed[data + index] ^= cast(u8, 1_u32 << cast(u32, index % 8))
        discard decodeError(changed.toSlice())
    }

    checkPicture("avif-libaom-444-photo", .RGB8, tolerance: 1)
}

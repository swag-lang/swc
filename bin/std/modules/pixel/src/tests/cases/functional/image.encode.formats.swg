#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

struct MalformedImage
{
    #[Serialization.Key("pixels")]
    pixels: Array!{u8}

    #[Serialization.Key("metadata")]
    metadata: Array!{ImageMetadata}

    #[Serialization.Key("byteCount")]
    byteCount: u64
    width:     s32
    height:    s32

    #[Serialization.Key("rowStride")]
    rowStride: s32

    #[Serialization.Key("pixelFormat")]
    pixelFormat: PixelFormat

    #[Serialization.Key("alphaMode")]
    alphaMode: AlphaMode

    #[Serialization.Key("bitsPerPixel")]
    bitsPerPixel: u8

    #[Serialization.Key("bytesPerPixel")]
    bytesPerPixel: u8
}

func makeMalformedImage()->Image
{
    var malformed: MalformedImage
    malformed.pixels.add(1)
    malformed.pixels.add(2)
    malformed.pixels.add(3)
    malformed.pixels.add(4)
    malformed.byteCount     = 4
    malformed.width         = 2
    malformed.height        = 1
    malformed.rowStride     = 8
    malformed.pixelFormat   = .RGBA8
    malformed.alphaMode     = .Straight
    malformed.bitsPerPixel  = 32
    malformed.bytesPerPixel = 4

    let schema = expect Guid128.parse("bd5a9de7-f2d9-4cca-bb98-de846a35416b")
    let bytes  = expect Serialization.TagBin.encodeNamed(ref malformed, #typeof(malformed), schema)
    let image  = Memory.new!{Image}()
    expect Serialization.TagBin.decodeNamed(bytes.toSlice(), image, Image, schema)
    return image
}

// Invalid image geometry is rejected before a format encoder reads the pixel buffer.
#test
{
    let image = makeMalformedImage()
    Swag.require(not image.isValid())

    var error: Swag.Error
    discard catch image.encode("image.bmp") into error
    Swag.require(error.value() is Errors.InvalidFormatError)
}

// Fixed-format callers keep the same clipboard bytes and decoder limits as filename dispatch.
#test
{
    const Samples: [8] u8 = [200, 80, 14, 128, 24, 132, 220, 255]
    let straight = Image.create(2, 1, .RGBA8, Samples)
    let image    = straight.convertedAlphaTo(.Premultiplied)

    let pngOptions  = Png.EncodeOptions{compressionLevel: .BestSpeed}
    let png         = expect Png.encodeToBytes(image, pngOptions)
    let expectedPng = expect image.encodeToBytes("clipboard.png", pngOptions)
    Swag.require(Slice.equals(png.toSlice(), expectedPng.toSlice()))
    let fromPng     = expect Png.decode(png.toSlice())
    let expected    = expect Image.decode("clipboard.png", png.toSlice())
    Swag.require(fromPng.pixelFormat == expected.pixelFormat)
    Swag.require(Slice.equals(fromPng.pixels.toSlice(), expected.pixels.toSlice()))

    let bmpOptions = Bmp.EncodeOptions{fileHeader: false}
    let bmp        = expect Bmp.encodeToBytes(image, bmpOptions)
    let expectedBmp = expect image.encodeToBytes("clipboard.bmp", bmpOptions)
    Swag.require(Slice.equals(bmp.toSlice(), expectedBmp.toSlice()))
    let fromBmp     = expect Bmp.decode(bmp.toSlice())
    let expectedDib = expect Image.decode("clipboard.bmp", bmp.toSlice())
    Swag.require(fromBmp.pixelFormat == expectedDib.pixelFormat)
    Swag.require(Slice.equals(fromBmp.pixels.toSlice(), expectedDib.pixels.toSlice()))

    var pngError: Swag.Error
    discard catch Png.decode(png.toSlice(), {maxInputBytes: 1}) into pngError
    Swag.require(pngError.value() is Errors.UnsupportedFormatError)
    var bmpError: Swag.Error
    discard catch Bmp.decode(bmp.toSlice(), {maxPixels: 1}) into bmpError
    Swag.require(bmpError.value() is Errors.UnsupportedFormatError)
}

// Type-erased encoder options are rejected before any typed cast.
#test
{
    let image = Image.create(2, 2, .RGBA8)
    let wrongOptions: maybe any = true

    var bmpErrorOutcome: Swag.Error
    discard catch image.encode("image.bmp", wrongOptions) into bmpErrorOutcome
    Swag.require(bmpErrorOutcome.value() != null)

    var pngErrorOutcome: Swag.Error
    discard catch image.encode("image.png", wrongOptions) into pngErrorOutcome
    Swag.require(pngErrorOutcome.value() != null)

    var jpgErrorOutcome: Swag.Error
    discard catch image.encode("image.jpg", wrongOptions) into jpgErrorOutcome
    Swag.require(jpgErrorOutcome.value() != null)

    var tgaErrorOutcome: Swag.Error
    discard catch image.encode("image.tga", wrongOptions) into tgaErrorOutcome
    Swag.require(tgaErrorOutcome.value() != null)

    var tiffErrorOutcome: Swag.Error
    discard catch image.encode("image.tiff", wrongOptions) into tiffErrorOutcome
    Swag.require(tiffErrorOutcome.value() != null)
}

// BMP rejects grayscale, while TGA accepts 8-bit grayscale alongside its color layouts.
#test
{
    let formats = [PixelFormat.Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16, .GrayF16, .GrayAlphaF16, .GrayF32, .GrayAlphaF32, .RGB16, .RGBA16, .RGBF16, .RGBAF16, .RGBF32, .RGBAF32]
    for format in formats
    {
        var image = Image.create(3, 2, format)
        image.clear()
        var bmpErrorOutcome: Swag.Error
        discard catch image.encode("image.bmp") into bmpErrorOutcome
        let bmpError = bmpErrorOutcome.value()
        Swag.require(bmpError != null)
        if format != .Gray8
        {
            var tgaErrorOutcome: Swag.Error
            discard catch image.encode("image.tga") into tgaErrorOutcome
            let tgaError = tgaErrorOutcome.value()
            Swag.require(tgaError != null)
            var rleErrorOutcome: Swag.Error
            discard catch image.encode("image.tga", Tga.EncodeOptions{rle: true}) into rleErrorOutcome
            let rleError = rleErrorOutcome.value()
            Swag.require(rleError != null)
        }
    }
}

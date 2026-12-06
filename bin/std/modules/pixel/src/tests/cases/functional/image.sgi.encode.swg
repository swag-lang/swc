#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

#test
{
    const Width  = 513
    const Height = 3
    let formats = [PixelFormat.Gray8, .Gray16, .RGB8, .BGR8, .RGB16, .RGBA8, .BGRA8, .RGBA16]
    for format in formats
    {
        var image       = Image.create(Width, Height, format)
        let sampleBytes = format.bitDepth() / 8
        let channels    = cast(s32, image.bytesPerPixel / sampleBytes)
        let source      = image.pixels.storage()
        for y in Height
        {
            for x in Width
            {
                for channel in channels
                {
                    let index = (y * Width + x) * channels + channel
                    let mixed = x >= 211 and x < 495 ? channel * 1031 + y * 257 : (x * 509 + channel * 53 + y * 11)
                    if sampleBytes == 1
                    {
                        source[index] = cast(u8, mixed & 255)
                    }
                    else
                    {
                        cast([*] u16, source)[index] = cast(u16, mixed & 65535)
                    }
                }
            }
        }

        let expectedFormat = format == .BGR8 ? PixelFormat.RGB8 : (format == .BGRA8 ? PixelFormat.RGBA8 : format)
        let expected       = image.convertedTo(expectedFormat)
        let repeatKinds    = [Sgi.Storage.Raw, .Rle]
        for storage in repeatKinds
        {
            for extension in ["image.sgi", "image.RGB", "image.rgba", "image.bw"]
            {
                Swag.require(Image.canSave(extension))
                let bytes = expect image.encodeToBytes(extension, Sgi.EncodeOptions{storage: storage})
                Swag.require(bytes[0] == 1 and
                             bytes[1] == 218 and
                             bytes[2] == cast(u8, storage) and
                             bytes[3] == sampleBytes)
                let probe = expect Image.decode(extension, bytes.toSlice(), {decodePixels: false})
                Swag.require(probe.width == Width and
                             probe.height == Height and
                             probe.pixelFormat == expectedFormat)
                let result = expect Image.decode(extension, bytes.toSlice())
                Swag.require(Slice.equals(result.pixels.toSlice(), expected.pixels.toSlice()))
            }
        }
    }
}

#test
{
    var single = Image.create(1, 1, .Gray16)
    cast([*] u16, single.pixels.storage())[0] = 0xA1B2
    let bytes = expect single.encodeToBytes("one-row.sgi")
    Swag.require(bytes[4] == 0 and bytes[5] == 2)
    let decoded = expect Image.decode("one-row.sgi", bytes.toSlice())
    Swag.require(Slice.equals(single.pixels.toSlice(), decoded.pixels.toSlice()))

    let source = Image.create(65536, 1, .Gray8)
    var error: Swag.Error
    discard catch source.encode("test.sgi") into error
    Swag.require(error.value() is UnsupportedFormatError)
    let unsupported = Image.create(1, 1, .GrayAlpha8)
    discard catch unsupported.encode("test.sgi") into error
    Swag.require(error.value() is UnsupportedFormatError)
    let wrong = Image.create(1, 1, .RGB8)
    discard catch wrong.encode("test.sgi", Png.EncodeOptions{}) into error
    Swag.require(error.value() is BadParameterError)
}

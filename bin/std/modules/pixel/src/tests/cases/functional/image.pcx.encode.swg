#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

// Exercise literal endings, escaped bytes, and runs of 63 and 64 samples in odd-width planes.
#test
{
    const Width  = 65
    const Height = 4
    var rgb    = Image.create(Width, Height, .RGB8)
    let pixels = rgb.pixels.storage()
    for y in Height
    {
        for x in Width
        {
            let index = (y * Width + x) * 3
            pixels[index]     = x < 64 ? cast(u8, 41 + y) : (y & 1 ? 0xC0_u8 : 0xBF_u8)
            pixels[index + 1] = x < 63 ? cast(u8, 201 + y) : cast(u8, 17 + x)
            pixels[index + 2] = cast(u8, (11 * x + 17 * y) & 255)
        }
    }

    let bgr = rgb.convertedTo(.BGR8)
    let frames: [2] *const Image = [ref rgb, ref bgr]
    for source in frames
    {
        Swag.require(Image.canSave("encode.PCX"))
        let bytes = expect source.encodeToBytes("encode.PCX")
        Swag.require(bytes[0] == 10 and bytes[1] == 5 and bytes[2] == 1 and bytes[3] == 8)
        Swag.require(bytes[65] == 3 and bytes[66] == 66 and bytes[67] == 0)
        let roundtrip = expect Image.decode("encode.pcx", bytes.toSlice())
        Swag.require(roundtrip.width == Width and roundtrip.height == Height)
        Swag.require(roundtrip.pixelFormat == .RGB8 and Slice.equals(roundtrip.pixels.toSlice(), rgb.pixels.toSlice()))
    }
}

#test
{
    var gray = Image.create(17, 3, .Gray8)
    for i in gray.pixels.count
    {
        gray.pixels[i] = cast(u8, (13 * i + 137) & 255)
    }

    let data = expect gray.encodeToBytes("gray.pcx")
    Swag.require(data[3] == 8 and data[65] == 1 and data[66] == 18 and data[data.count - 769] == 12)
    let decoded = expect Image.decode("gray.pcx", data.toSlice())
    let rgb     = gray.convertedTo(.RGB8)
    Swag.require(Slice.equals(decoded.pixels.toSlice(), rgb.pixels.toSlice()))

    for i in gray.pixels.count
    {
        gray.pixels[i] = i % 3 ? 255 : 0
    }

    let mono = expect gray.encodeToBytes("mono.pcx", Pcx.EncodeOptions{monochrome: true})
    Swag.require(mono[3] == 1 and mono[65] == 1 and mono[66] == 4)
    let unpacked = expect Image.decode("mono.pcx", mono.toSlice())
    Swag.require(unpacked.pixelFormat == .Gray8 and Slice.equals(gray.pixels.toSlice(), unpacked.pixels.toSlice()))

    gray.pixels[1] = 128
    var error: Swag.Error
    discard catch gray.encode("mono.pcx", Pcx.EncodeOptions{monochrome: true}) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    let wide  = Image.create(65535, 1, .Gray8)
    let tall  = Image.create(1, 65537, .Gray8)
    let rgba  = Image.create(3, 5, .RGBA8)
    let color = Image.create(3, 5, .BGR8)
    for source in [ref wide, ref tall, ref rgba]
    {
        var error: Swag.Error
        discard catch source.encode("invalid.pcx") into error
        Swag.require(error.value() is UnsupportedFormatError)
    }

    var error: Swag.Error
    discard catch color.encode("invalid.pcx", Pcx.EncodeOptions{monochrome: true}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch color.encode("invalid.pcx", Png.EncodeOptions{}) into error
    Swag.require(error.value() is BadParameterError)
}

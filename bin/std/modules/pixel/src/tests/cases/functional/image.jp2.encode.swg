#global if #command == Swag.CompilerCommand.Test
#global private

using Core, Core.Errors

#test
{
    Swag.require(Image.canSave("frame.JP2"))
    var source = Image.create(77, 61, .Gray8)
    for index in source.pixels.count
    {
        source.pixels[index] = cast(u8, (index * 73 + (index / 77) * 47) & 255)
    }

    let bytes  = expect source.encodeToBytes("frame.jp2", Jp2.EncodeOptions{maximumLevels: 3, tileSide: 64})
    let actual = expect Image.decode("frame.jp2", bytes.toSlice())
    Swag.require(actual.width == 77 and actual.height == 61 and actual.pixelFormat == .Gray8)
    Swag.require(Slice.equals(source.pixels.toSlice(), actual.pixels.toSlice()))
}

#test
{
    var source = Image.create(137, 83, .RGBA16)
    let pixels = cast([*] u16, source.pixels.storage())
    for index in source.pixels.count / 2
    {
        pixels[index] = cast(u16, (index * 971 + (index >> 4) * 63) & 65535)
    }

    let bytes  = expect source.encodeToBytes("frame.jp2", Jp2.EncodeOptions{maximumLevels: 2, tileSide: 64})
    let actual = expect Image.decode("frame.jp2", bytes.toSlice())
    Swag.require(actual.width == 137 and actual.height == 83 and actual.pixelFormat == .RGBA16)
    Swag.require(Slice.equals(source.pixels.toSlice(), actual.pixels.toSlice()))
}

#test
{
    var gray = Image.create(130, 77, .Gray8)
    Memory.set(gray.pixels.storage(), 128, gray.pixels.count)
    let zero   = expect gray.encodeToBytes("zero.jp2", Jp2.EncodeOptions{maximumLevels: 0, tileSide: 64})
    let actual = expect Image.decode("zero.jp2", zero.toSlice())
    Swag.require(Slice.equals(gray.pixels.toSlice(), actual.pixels.toSlice()))

    var bgr = Image.create(17, 15, .BGR8)
    for index in bgr.pixels.count
    {
        bgr.pixels[index] = cast(u8, (341 * index) & 255)
    }

    let bytes  = expect bgr.encodeToBytes("colors.jp2")
    let colors = expect Image.decode("colors.jp2", bytes.toSlice())
    let rgb    = bgr.convertedTo(.RGB8)
    Swag.require(colors.pixelFormat == .RGB8 and Slice.equals(colors.pixels.toSlice(), rgb.pixels.toSlice()))

    var error: Swag.Error
    discard catch bgr.encodeToBytes("bad.jp2", Jp2.EncodeOptions{tileSide: 80}) into error
    Swag.require(error.value() is BadParameterError)
}

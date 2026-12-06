#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func setRlaWord(data: [*] u8, value: u16)
{
    cast([*] u16, data)[0] = Math.nativeToBigEndian(value)
}

func setRlaOffset(data: [*] u8, value: u32)
{
    cast([*] u32, data)[0] = Math.nativeToBigEndian(value)
}

func makeRla(raster: [..] const u8, width, height: u16, colors, matte, depth, matteDepth: u16)->Array!{u8}
{
    const HeaderSize = 740
    var buffer: Array!{u8}
    buffer.resize(HeaderSize + cast(u64, height) * 4)
    let header = buffer.storage()
    setRlaWord(header + 2, width - 1)
    setRlaWord(header + 6, height - 1)

    // The active window can be offset or extend outside the full window.
    setRlaWord(header + 8, 0xFFFE)
    setRlaWord(header + 10, width - 1 - 2)
    setRlaWord(header + 14, height - 1)
    setRlaWord(header + 18, depth == 32 ? 4 : 0)
    setRlaWord(header + 20, colors)
    setRlaWord(header + 22, matte)
    setRlaWord(header + 26, 0xFFFE)
    setRlaWord(header + 658, depth)
    setRlaWord(header + 660, matteDepth == 32 ? 4 : 0)
    setRlaWord(header + 662, matteDepth)
    setRlaOffset(header + HeaderSize, cast(u32, buffer.count))
    buffer.add(raster)
    return #move buffer
}

#test
{
    const Raster: [35] u8 = [
        0, 2, 2, 10, 0, 4, 0xFD, 20, 21, 22, 0, 2, 2, 30, 0, 4, 0xFD, 40, 41, 42,
        0, 2, 2, 50, 0, 2, 2, 60, 0, 2, 2, 70, 0, 1, 0]
    var data = makeRla(Raster, 3, 2, 3, 1, 8, 8)

    // The active window has its own row addresses, independent of physical order.
    let top = cast(u32, 740 + 8 + 20)
    setRlaOffset(data.storage() + 740, top)
    setRlaOffset(data.storage() + 744, 740 + 8)

    var error: Swag.Error
    discard catch Image.decode("window.RLA", data.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)

    data.resize(data.count - 3)
    const LastMatte: [4] u8 = [0, 2, 2, 80]
    data.add(LastMatte)
    let image = expect Image.decode("window.RLA", data.toSlice())
    const Expected: [24] u8 = [50, 60, 70, 80, 50, 60, 70, 80, 50, 60, 70, 80, 10, 20, 30, 40, 10, 21, 30, 41, 10, 22, 30, 42]
    Swag.require(image.width == 3 and image.height == 2 and image.pixelFormat == .RGBA8)
    Swag.require(Slice.equals(image.pixels.toSlice(), Expected))

    let probe = expect Image.decode("window.rla", data.toSlice(), {decodePixels: false})
    Swag.require(probe.width == 3 and probe.height == 2 and probe.pixels.isEmpty())
    var reader = expect ImageReader.decode("window.rla", data.toSlice())
    Swag.require(reader.info.frames.count == 1)
    let loaded = expect reader.read(0)
    Swag.require(Slice.equals(loaded.pixels.toSlice(), Expected))
}

#test
{
    // One 10-bit color plane stored most significant byte first, and one 8-bit matte.
    const Raster: [16] u8 = [0, 8, 0xFD, 0, 2, 3, 0xFD, 9, 0, 255, 0, 4, 0xFD, 0, 128, 255]
    let data  = makeRla(Raster, 3, 1, 1, 1, 10, 8)
    let image = expect Image.decode("mixed.rla", data.toSlice())
    Swag.require(image.width == 3 and image.height == 1 and image.pixelFormat == .GrayAlpha16)
    const Expected: [6] u16 = [577, 0, 32800, 32896, 65535, 65535]
    let samples = cast([*] const u16, image.pixels.storage())
    for i in Expected.count
    {
        Swag.require(samples[i] == Expected[i])
    }
}

#test
{
    // Floating point channels are literal little-endian words in IMGLIB files.
    const Raster: [42] u8 = [
        0, 12, 0, 0, 0x80, 0x3F, 0, 0, 0, 0xC0, 0, 0, 0x80, 0x40,
        0, 12, 0, 0, 0, 0x3F, 0, 0, 0x80, 0x3F, 0, 0, 0x80, 0xBF,
        0, 12, 0, 0, 0, 0x40, 0, 0, 0, 0, 0, 0, 0xC0, 0x3F]
    let data  = makeRla(Raster, 3, 1, 3, 0, 32, 0)
    let image = expect Image.decode("float.rla", data.toSlice())
    Swag.require(image.pixelFormat == .RGBF32)
    let samples = cast([*] const f32, image.pixels.storage())
    const Expected: [9] f32 = [1, 0.5, 2, -2, 1, 0, 4, -1, 1.5]
    for i in Expected.count
    {
        Swag.require(samples[i] == Expected[i])
    }
}

#test
{
    var data = makeRla([0_u8, 2, 2, 42], 3, 1, 1, 0, 8, 0)
    var error: Swag.Error
    discard catch Image.decode("limited.rla", data.toSlice(), {maxPixels: 2}) into error
    Swag.require(error.value() is UnsupportedFormatError)

    data[746] = 3
    discard catch Image.decode("long-run.rla", data.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)

    setRlaOffset(data.storage() + 740, 743)
    discard catch Image.decode("offset.rla", data.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)

    setRlaWord(data.storage() + 612, 1)
    discard catch Image.decode("field.rla", data.toSlice()) into error
    Swag.require(error.value() is UnsupportedFormatError)
}

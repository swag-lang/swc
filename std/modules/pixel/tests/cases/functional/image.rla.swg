#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

func setRlaWord(data: [..] u8, value: u16)
{
    Slice.storeAt(data, 0, cast(u16, Math.nativeToBigEndian(value)))
}

func setRlaOffset(data: [..] u8, value: u32)
{
    Slice.storeAt(data, 0, cast(u32, Math.nativeToBigEndian(value)))
}

func makeRla(raster: [..] const u8, width, height: u16, colors, matte, depth, matteDepth: u16)->Array!{u8}
{
    const HeaderSize = 740
    var buffer: Array!{u8}
    buffer.resize(HeaderSize + cast(u64, height) * 4)
    let header = buffer.toSlice()
    setRlaWord(header[2 until header.count], width - 1)
    setRlaWord(header[6 until header.count], height - 1)

    // The active window can be offset or extend outside the full window.
    setRlaWord(header[8 until header.count], 0xFFFE)
    setRlaWord(header[10 until header.count], width - 1 - 2)
    setRlaWord(header[14 until header.count], height - 1)
    setRlaWord(header[18 until header.count], depth == 32 ? 4 : 0)
    setRlaWord(header[20 until header.count], colors)
    setRlaWord(header[22 until header.count], matte)
    setRlaWord(header[26 until header.count], 0xFFFE)
    setRlaWord(header[658 until header.count], depth)
    setRlaWord(header[660 until header.count], matteDepth == 32 ? 4 : 0)
    setRlaWord(header[662 until header.count], matteDepth)
    setRlaOffset(header[HeaderSize until header.count], cast(u32, buffer.count))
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
    setRlaOffset(data.toSlice()[740 until data.count], top)
    setRlaOffset(data.toSlice()[744 until data.count], 740 + 8)

    requireError(try Image.decode("window.RLA", data.toSlice()), InvalidFormatError)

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
    let samples = pixelValues!{u16}(image.pixels.toSlice())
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
    let samples = pixelValues!{f32}(image.pixels.toSlice())
    const Expected: [9] f32 = [1, 0.5, 2, -2, 1, 0, 4, -1, 1.5]
    for i in Expected.count
    {
        Swag.require(samples[i] == Expected[i])
    }
}

#test
{
    var data = makeRla([0_u8, 2, 2, 42], 3, 1, 1, 0, 8, 0)
    requireError(try Image.decode("limited.rla", data.toSlice(), {maxPixels: 2}), UnsupportedFormatError)

    data[746] = 3
    requireError(try Image.decode("long-run.rla", data.toSlice()), InvalidFormatError)

    setRlaOffset(data.toSlice()[740 until data.count], 743)
    requireError(try Image.decode("offset.rla", data.toSlice()), InvalidFormatError)

    setRlaWord(data.toSlice()[612 until data.count], 1)
    requireError(try Image.decode("field.rla", data.toSlice()), UnsupportedFormatError)
}

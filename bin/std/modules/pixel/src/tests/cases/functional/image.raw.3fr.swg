#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

func writeThreeFrField(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

func threeFrFixture(pixels: [..] const u8, jpeg: bool)->Array!{u8}
{
    const RootOffset  = 8_u32
    const BitsOffset  = RootOffset + 2 + 14 * 12 + 4
    const MakeOffset  = BitsOffset + 6
    const SensorIfd   = MakeOffset + 12
    const PixelOffset = SensorIfd + 2 + 5 * 12 + 4
    let width  = jpeg ? 1024 : 3
    let height = jpeg ? 768 : 2

    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writer.writeBytes(cast([..] const u8, "II"))
    writer.writeLittleEndian(42_u16)
    writer.writeLittleEndian(RootOffset)
    writer.writeLittleEndian(14_u16)
    writeThreeFrField(ref writer, 254, 4, 1, 1)
    writeThreeFrField(ref writer, 256, 4, 1, width)
    writeThreeFrField(ref writer, 257, 4, 1, height)
    writeThreeFrField(ref writer, 258, 3, 3, BitsOffset)
    writeThreeFrField(ref writer, 259, 3, 1, jpeg ? 7 : 1)
    writeThreeFrField(ref writer, 262, 3, 1, jpeg ? 6 : 2)
    writeThreeFrField(ref writer, 271, 2, 11, MakeOffset)
    writeThreeFrField(ref writer, 273, 4, 1, PixelOffset)
    writeThreeFrField(ref writer, 274, 3, 1, 6)
    writeThreeFrField(ref writer, 277, 3, 1, 3)
    writeThreeFrField(ref writer, 278, 4, 1, height)
    writeThreeFrField(ref writer, 279, 4, 1, cast(u32, pixels.count))
    writeThreeFrField(ref writer, 284, 3, 1, 1)
    writeThreeFrField(ref writer, 330, 4, 1, SensorIfd)
    writer.writeLittleEndian(0_u32)

    for 3
    {
        writer.writeLittleEndian(8_u16)
    }

    writer.writeBytes(cast([..] const u8, "Hasselblad\0\0"))

    // The full-resolution CFA strip also uses JPEG compression and lies outside this fixture.
    writer.writeLittleEndian(5_u16)
    writeThreeFrField(ref writer, 254, 4, 1, 0)
    writeThreeFrField(ref writer, 259, 3, 1, 7)
    writeThreeFrField(ref writer, 262, 3, 1, 32803)
    writeThreeFrField(ref writer, 273, 4, 1, Swag.U32.Max)
    writeThreeFrField(ref writer, 279, 4, 1, 1048576)
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(pixels)
    return #move result
}

#test
{
    const RgbRows: [18] u8 = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0, 255, 0, 255, 0, 255, 255]
    let name = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-hasselblad-%.3FR", Guid128.random()))
    defer discard catch File.delete(name)
    let rgb = threeFrFixture(RgbRows, jpeg: false)
    expect File.writeAllBytes(name, rgb.toSlice())

    Swag.require(Raw.matchesFileName(name) and Image.canLoad(name))
    let bitmap = expect Raw.loadPreview(name)
    Swag.require(bitmap.format == .TiffRgb and bitmap.orientation == 6 and bitmap.encodedBytes == RgbRows.count)
    Swag.require(bitmap.image.width == 3 and bitmap.image.height == 2 and bitmap.image.pixelFormat == .RGB8)
    Swag.require(Memory.compare(bitmap.image.pixels.storage(), RgbRows.buffer + 9, 9) == 0)
    Swag.require(Memory.compare(bitmap.image.pixels.storage() + 9, RgbRows.buffer, 9) == 0)

    // The TIFF signature wins over the RAW extension hint and applies its orientation.
    Swag.require(Raw.matchesFileName("hasselblad.FfF") and Image.canLoad("hasselblad.FfF"))
    let fff      = expect Image.decode("hasselblad.FfF", rgb.toSlice())
    let oriented = bitmap.image.oriented(bitmap.orientation)
    Swag.require(fff.width == oriented.width and fff.height == oriented.height)
    Swag.require(fff.pixelFormat == oriented.pixelFormat and fff.pixels.count == oriented.pixels.count)
    Swag.require(Memory.compare(fff.pixels.storage(), oriented.pixels.storage(), fff.pixels.count) == 0)

    let jpeg    = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let fixture = threeFrFixture(jpeg.toSlice(), jpeg: true)
    expect File.writeAllBytes(name, fixture.toSlice())
    let preview   = expect Raw.loadPreview(name)
    let reference = expect Image.decode("reference.jpg", jpeg.toSlice())
    Swag.require(preview.format == .JPEG and preview.orientation == 6 and preview.encodedBytes == jpeg.count)
    Swag.require(preview.image.width == reference.width and preview.image.height == reference.height)
    Swag.require(preview.image.pixelFormat == reference.pixelFormat and preview.image.pixels.count == reference.pixels.count)
    Swag.require(Memory.compare(preview.image.pixels.storage(), reference.pixels.storage(), reference.pixels.count) == 0)
}

#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func writeEpsonEntry(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeBigEndian(tag)
    writer.writeBigEndian(kind)
    writer.writeBigEndian(count)
    writer.writeBigEndian(value)
}

func makeEpsonFixture(jpeg: [..] const u8, withRgb: bool, invalidPreview = false)->Array!{u8}
{
    const Make = "SEIKO EPSON CORP.\0"
    let count     = withRgb ? 11_u16 : 3_u16
    let make      = 14_u32 + cast(u32, count) * 12
    let exif      = make + Make.count
    let note      = exif + 18
    let bits      = note + 26
    let rgb       = bits + (withRgb ? 6 : 0)
    let preview   = rgb + (withRgb ? 3 : 0)
    let jpegBytes = cast(u32, jpeg.count)

    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writer.writeBigEndian(0x4D4D_u16)
    writer.writeBigEndian(42_u16)
    writer.writeBigEndian(8_u32)
    writer.writeBigEndian(count)
    if withRgb
    {
        writeEpsonEntry(ref writer, 256, 4, 1, 1)
        writeEpsonEntry(ref writer, 257, 4, 1, 1)
        writeEpsonEntry(ref writer, 258, 3, 3, bits)
        writeEpsonEntry(ref writer, 259, 3, 1, 1 << 16)
        writeEpsonEntry(ref writer, 262, 3, 1, 2 << 16)
    }

    writeEpsonEntry(ref writer, 271, 2, Make.count, make)
    if withRgb
    {
        writeEpsonEntry(ref writer, 273, 4, 1, rgb)
    }

    writeEpsonEntry(ref writer, 274, 3, 1, 6 << 16)
    if withRgb
    {
        writeEpsonEntry(ref writer, 277, 3, 1, 3 << 16)
        writeEpsonEntry(ref writer, 279, 4, 1, 3)
    }

    writeEpsonEntry(ref writer, 34665, 4, 1, exif)
    writer.writeBigEndian(0_u32)
    writer.writeBytes(cast([..] const u8, Make))
    writer.writeBigEndian(1_u16)
    writeEpsonEntry(ref writer, 0x927C, 7, 26, note)
    writer.writeBigEndian(0_u32)
    const Header: [8] u8 = ['E', 'P', 'S', 'O', 'N', 0, 1, 0]
    writer.writeBytes(Header)
    writer.writeBigEndian(1_u16)
    writeEpsonEntry(ref writer, 0x0280, 1, jpegBytes, invalidPreview ? preview + 1 : preview)
    writer.writeBigEndian(0_u32)
    if withRgb
    {
        writer.writeBigEndian(8_u16)
        writer.writeBigEndian(8_u16)
        writer.writeBigEndian(8_u16)
        writer.writeBigEndian(0x12_u8)
        writer.writeBigEndian(0x34_u8)
        writer.writeBigEndian(0x56_u8)
    }

    writer.writeBigEndian(0xEE_u8)
    writer.writeBytes(jpeg[1 until jpeg.count])
    return #move result
}

#test
{
    let jpeg = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let file = makeEpsonFixture(jpeg.toSlice(), withRgb: true)
    let path = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-epson-%.ERF", Guid128.random()))
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, file.toSlice())
    Swag.require(Raw.matchesFileName(path) and Image.canLoad(path))

    let expected = expect Image.decode("expected.jpg", jpeg.toSlice())
    let preview  = expect Raw.loadPreview(path)
    Swag.require(preview.image.width == expected.width and
                 preview.image.height == expected.height and
                 preview.image.pixelFormat == expected.pixelFormat)
    Swag.require(preview.image.byteCount == expected.byteCount and Memory.compare(preview.image.pixels.storage(), expected.pixels.storage(), preview.image.byteCount) == 0)

    let probe = expect Raw.loadPreview(path, {decodePixels: false})
    Swag.require(probe.orientation == 6 and probe.encodedBytes == jpeg.count)
    Swag.require(probe.format == .JPEG and probe.image.width == expected.width and not probe.image.pixels.count)

    let tiny = expect Raw.loadPreview(path, preferredSide: 1)
    Swag.require(tiny.orientation == 6 and tiny.format == .TiffRgb and tiny.encodedBytes == 3)
    Swag.require(tiny.image.width == 1 and tiny.image.height == 1 and tiny.image.byteCount == 3)
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let hasRgb   = makeEpsonFixture(jpeg.toSlice(), withRgb: true, invalidPreview: true)
    let fallback = expect Image.decode("fallback.erf", hasRgb.toSlice())
    Swag.require(fallback.width == 1 and fallback.height == 1 and fallback.byteCount == 3)

    let noRgb = makeEpsonFixture(jpeg.toSlice(), withRgb: false, invalidPreview: true)
    var outcome: Swag.Error
    discard catch Image.decode("malformed.erf", noRgb.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

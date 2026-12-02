#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func writeOrfSensorEntry(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

func makeOrfSensorFixture(thumb: const [..] u8, malformedSensor = false)->Array!{u8}
{
    const Even = 512_u32
    const Odd  = Even + 2048
    let entries = thumb.count ? 13_u16 : 11_u16
    let strips  = 14_u32 + cast(u32, entries) * 12
    let counts  = strips + 8
    let exif    = counts + 8
    let maker   = exif + 42
    let matrix  = maker + 86
    let black   = matrix + 18
    let pattern = black + 8

    var bytes: #returntype
    var writer = ByteStream.openWrite(&bytes)
    writer.writeLittleEndian(0x4949_u16)
    writer.writeLittleEndian(0x5352_u16)
    writer.writeLittleEndian(8_u32)
    writer.writeLittleEndian(entries)
    writeOrfSensorEntry(&writer, 256, 4, 1, 8)
    writeOrfSensorEntry(&writer, 257, 4, 1, 4)
    writeOrfSensorEntry(&writer, 258, 3, 1, 12)
    writeOrfSensorEntry(&writer, 259, 3, 1, 1)
    writeOrfSensorEntry(&writer, 262, 3, 1, 2)
    writeOrfSensorEntry(&writer, 273, 4, 2, strips)
    writeOrfSensorEntry(&writer, 274, 3, 1, 6)
    writeOrfSensorEntry(&writer, 277, 3, 1, 1)
    writeOrfSensorEntry(&writer, 278, 4, 1, 2)
    writeOrfSensorEntry(&writer, 279, 4, 2, counts)
    if thumb.count
    {
        writeOrfSensorEntry(&writer, 513, 4, 1, Odd + 24)
        writeOrfSensorEntry(&writer, 514, 4, 1, cast(u32, thumb.count))
    }

    writeOrfSensorEntry(&writer, 34665, 4, 1, exif)
    writer.writeLittleEndian(0_u32)

    writer.writeLittleEndian(Even)
    writer.writeLittleEndian(Odd)
    writer.writeLittleEndian(24_u32)
    writer.writeLittleEndian(malformedSensor ? 23_u32 : 24_u32)
    writer.writeLittleEndian(3_u16)
    writeOrfSensorEntry(&writer, 0x927C, 7, 86, maker)
    writeOrfSensorEntry(&writer, 0xA001, 3, 1, 1)
    writeOrfSensorEntry(&writer, 0xA302, 7, 8, pattern)
    writer.writeLittleEndian(0_u32)

    const Header: [8] u8 = ['O', 'L', 'Y', 'M', 'P', 0, 1, 0]
    writer.writeBytes(Header)
    writer.writeLittleEndian(6_u16)
    writeOrfSensorEntry(&writer, 0x1011, 3, 9, matrix)
    writeOrfSensorEntry(&writer, 0x1012, 3, 4, black)
    writeOrfSensorEntry(&writer, 0x1017, 3, 2, 256)
    writeOrfSensorEntry(&writer, 0x1018, 3, 2, 256)
    writeOrfSensorEntry(&writer, 0x102E, 4, 1, 8)
    writeOrfSensorEntry(&writer, 0x102F, 4, 1, 4)
    writer.writeLittleEndian(0_u32)

    for index in 9
    {
        writer.writeLittleEndian(index % 4 ? 0_u16 : 256_u16)
    }

    for 4
    {
        writer.writeLittleEndian(0_u16)
    }

    const Bayer: [8] u8 = [2, 0, 2, 0, 0, 1, 1, 2]
    writer.writeBytes(Bayer)

    for phase in 2
    {
        while bytes.count < (phase ? Odd : Even)
        {
            writer.writeLittleEndian(0_u8)
        }

        for row in 2
        {
            let left  = phase or row ? 1024_u16 : 2048_u16
            let right = not phase ? 1024_u16 : row ? 2048_u16 : 0_u16
            for 4
            {
                writer.writeLittleEndian(cast(u8, left >> 4))
                writer.writeLittleEndian(cast(u8, ((left & 15) << 4) | (right >> 8)))
                writer.writeLittleEndian(cast(u8, right & 255))
            }
        }
    }

    writer.writeBytes(thumb)
    return #move bytes
}

#test
{
    var empty: Array!{u8}
    let bytes = makeOrfSensorFixture(empty.toSlice())
    let path  = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-orf-sensor-%.orf", Guid128.random()))
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())
    let preview = expect Raw.loadPreview(path)
    Swag.require(preview.format == .Developed and preview.orientation == 6 and preview.encodedBytes == 48)
    Swag.require(preview.image.width == 4 and preview.image.height == 2 and preview.image.pixelFormat == .RGB8)
    let top    = preview.image.pixelColor(0, 0)
    let bottom = preview.image.pixelColor(0, 1)
    Swag.require(top.r == 188 and top.g == 137 and top.b == 0)
    Swag.require(bottom.r == 137 and bottom.g == 137 and bottom.b == 188)

    var outcome: Swag.Error
    let truncated = bytes.toSlice()[0 until bytes.count - 1]
    discard catch Image.decode("truncated.orf", truncated) as outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

#test
{
    let source = Image.create(1, 1, .BGR8, [16_u8, 32, 64])
    let jpeg   = expect source.encode("thumbnail.jpg")
    let bytes  = makeOrfSensorFixture(unwrap jpeg.toSlice())
    let full   = expect Image.decode("camera.orf", bytes.toSlice())
    Swag.require(full.width == 4 and full.height == 2)

    let byArea   = expect Image.decode("bounded.orf", bytes.toSlice(), {maxPixels: 1})
    let bySize   = expect Image.decode("bounded.orf", bytes.toSlice(), {maxDecodedBytes: 3})
    let expected = expect Image.decode("thumbnail.jpg", jpeg.toSlice())
    Swag.require(byArea.width == 1 and byArea.height == 1 and byArea.pixels.toSlice() == expected.pixels.toSlice())
    Swag.require(bySize.width == 1 and bySize.height == 1 and bySize.pixels.toSlice() == expected.pixels.toSlice())

    let malformed = makeOrfSensorFixture(unwrap jpeg.toSlice(), malformedSensor: true)
    let fallback  = expect Image.decode("bad-sensor.orf", malformed.toSlice())
    Swag.require(fallback.width == 1 and
                 fallback.height == 1 and
                 fallback.pixels.toSlice() == expected.pixels.toSlice())
}

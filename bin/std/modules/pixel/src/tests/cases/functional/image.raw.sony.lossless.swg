#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func sonyLosslessField(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

#test
{
    const Tile: [77] u8 = [
        0xFF, 0xD8, 0xFF, 0xC3, 0x00, 0x14, 0x0E, 0x00, 0x02, 0x00, 0x02, 0x04,
        0x01, 0x11, 0x00, 0x02, 0x11, 0x00, 0x03, 0x11, 0x00, 0x04, 0x11, 0x00,
        0xFF, 0xC4, 0x00, 0x14, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x04, 0xFF, 0xDA,
        0x00, 0x0E, 0x04, 0x01, 0x00, 0x02, 0x00, 0x03, 0x00, 0x04, 0x00, 0x01,
        0x00, 0x00, 0x42, 0x54, 0xB6, 0x0D, 0xA2, 0x39, 0x8A, 0x47, 0xB9, 0xAC,
        0xFF, 0xD9, 0xFF, 0xFF, 0xFF
    ]
    const Samples: [16] u16 = [8200, 8201, 8212, 8189, 8202, 8203, 8215, 8190, 8192, 8192, 8207, 8206, 8192, 8192, 8205, 8204]
    const RootOffset = 8_u32
    const MakeOffset = RootOffset + 2 + 15 * 12 + 4
    const TileOffset = MakeOffset + 6
    var fixture: Array!{u8}
    var writer = ByteStream.openWrite(&fixture)
    writer.writeBytes(cast(const [..] u8, "II"))
    writer.writeLittleEndian(42_u16)
    writer.writeLittleEndian(RootOffset)
    writer.writeLittleEndian(15_u16)
    sonyLosslessField(&writer, 254, 4, 1, 0)
    sonyLosslessField(&writer, 256, 4, 1, 4)
    sonyLosslessField(&writer, 257, 4, 1, 4)
    sonyLosslessField(&writer, 258, 3, 1, 14)
    sonyLosslessField(&writer, 259, 3, 1, 7)
    sonyLosslessField(&writer, 262, 3, 1, 32803)
    sonyLosslessField(&writer, 271, 2, 5, MakeOffset)
    sonyLosslessField(&writer, 274, 3, 1, 6)
    sonyLosslessField(&writer, 277, 3, 1, 1)
    sonyLosslessField(&writer, 322, 4, 1, 4)
    sonyLosslessField(&writer, 323, 4, 1, 4)
    sonyLosslessField(&writer, 324, 4, 1, TileOffset)
    sonyLosslessField(&writer, 325, 4, 1, Tile.count)
    sonyLosslessField(&writer, 33421, 3, 2, 0x0002_0002)
    sonyLosslessField(&writer, 33422, 1, 4, 0x0201_0100)
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(cast(const [..] u8, "SONY\0\0"))
    writer.writeBytes(Tile)

    let sensor = expect Raw.decodeSonySensor(fixture.toSlice(), {})
    Swag.require(sensor.width == 4 and sensor.height == 4 and sensor.bits == 14 and sensor.orientation == 6)
    Swag.require(sensor.samples.count == 16)
    Swag.require(Memory.compare(sensor.samples.storage(), Samples.buffer, #sizeof(Samples)) == 0)

    var error: Swag.Error
    discard catch Raw.decodeSonySensor(fixture.toSlice(), {maxDecodedBytes: 31}) as error
    Swag.require(error.value() is UnsupportedFormatError)
    fixture[fixture.count - 1] = 0
    discard catch Raw.decodeSonySensor(fixture.toSlice(), {}) as error
    Swag.require(error.value() is InvalidFormatError)
}

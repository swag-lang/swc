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
        0xFF, 0xD9, 0xFF, 0xFF, 0xFF]
    const Samples: [16] u16 = [8200, 8201, 8212, 8189, 8202, 8203, 8215, 8190, 8192, 8192, 8207, 8206, 8192, 8192, 8205, 8204]
    const RootOffset        = 8_u32
    const MakeOffset        = RootOffset + 2 + 21 * 12 + 4
    const ModelOffset       = MakeOffset + 6
    const BlackOffset       = ModelOffset + 6
    const BalanceOffset     = BlackOffset + 8
    const OriginOffset      = BalanceOffset + 8
    const SizeOffset        = OriginOffset + 8
    const TileOffset        = SizeOffset + 8
    var fixture: Array!{u8}
    var writer = ByteStream.openWrite(ref fixture)
    writer.writeBytes(cast([..] const u8, "II"))
    writer.writeLittleEndian(42_u16)
    writer.writeLittleEndian(RootOffset)
    writer.writeLittleEndian(21_u16)
    sonyLosslessField(ref writer, 254, 4, 1, 0)
    sonyLosslessField(ref writer, 256, 4, 1, 4)
    sonyLosslessField(ref writer, 257, 4, 1, 4)
    sonyLosslessField(ref writer, 258, 3, 1, 14)
    sonyLosslessField(ref writer, 259, 3, 1, 7)
    sonyLosslessField(ref writer, 262, 3, 1, 32803)
    sonyLosslessField(ref writer, 271, 2, 5, MakeOffset)
    sonyLosslessField(ref writer, 272, 2, 6, ModelOffset)
    sonyLosslessField(ref writer, 274, 3, 1, 6)
    sonyLosslessField(ref writer, 277, 3, 1, 1)
    sonyLosslessField(ref writer, 322, 4, 1, 4)
    sonyLosslessField(ref writer, 323, 4, 1, 4)
    sonyLosslessField(ref writer, 324, 4, 1, TileOffset)
    sonyLosslessField(ref writer, 325, 4, 1, Tile.count)
    sonyLosslessField(ref writer, 0x7310, 3, 4, BlackOffset)
    sonyLosslessField(ref writer, 0x7313, 8, 4, BalanceOffset)
    sonyLosslessField(ref writer, 33421, 3, 2, 0x0002_0002)
    sonyLosslessField(ref writer, 33422, 1, 4, 0x0201_0100)
    sonyLosslessField(ref writer, 50717, 3, 1, 16_383)
    sonyLosslessField(ref writer, 50719, 4, 2, OriginOffset)
    sonyLosslessField(ref writer, 50720, 4, 2, SizeOffset)
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(cast([..] const u8, "SONY\0\0"))
    writer.writeBytes(cast([..] const u8, "ZV-E1\0"))
    for value in [512_u16, 512, 512, 512, 2548, 1024, 1024, 1509]
    {
        writer.writeLittleEndian(value)
    }

    for value in [0_u32, 0, 4, 4]
    {
        writer.writeLittleEndian(value)
    }

    writer.writeBytes(Tile)

    let sensor = expect Raw.decodeSonySensor(fixture.toSlice(), {})
    Swag.require(sensor.width == 4 and sensor.height == 4 and sensor.bits == 14 and sensor.orientation == 6)
    Swag.require(sensor.samples.count == 16)
    Swag.require(Memory.compare(sensor.samples.storage(), Samples.buffer, #sizeof(Samples)) == 0)

    let name = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-sony-lossless-%.ARW", Guid128.random()))
    defer discard catch File.delete(name)
    expect File.writeAllBytes(name, fixture.toSlice())
    let full = expect Raw.loadPreview(name)
    Swag.require(full.image.width == 2 and full.image.height == 2 and full.orientation == 6)
    Swag.require(full.encodedBytes == Tile.count and full.format == .Developed)
    let small = expect Raw.loadPreview(name, {maxDecodedBytes: 32}, rasterSide: 1)
    Swag.require(small.image.width == 1 and small.image.height == 1 and small.orientation == 6)
    Swag.require(Memory.compare(small.image.pixels.storage(), full.image.pixels.storage() + 3, 3) == 0)

    var error: Swag.Error
    discard catch Raw.loadPreview(name, {maxDecodedBytes: 31}, rasterSide: 1) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Raw.decodeSonySensor(fixture.toSlice(), {maxDecodedBytes: 31}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    fixture[fixture.count - 1] = 0
    discard catch Raw.decodeSonySensor(fixture.toSlice(), {}) into error
    Swag.require(error.value() is InvalidFormatError)
}

#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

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
    writeLittleTiffEntry(ref writer, 254, 4, 1, 0)
    writeLittleTiffEntry(ref writer, 256, 4, 1, 4)
    writeLittleTiffEntry(ref writer, 257, 4, 1, 4)
    writeLittleTiffEntry(ref writer, 258, 3, 1, 14)
    writeLittleTiffEntry(ref writer, 259, 3, 1, 7)
    writeLittleTiffEntry(ref writer, 262, 3, 1, 32803)
    writeLittleTiffEntry(ref writer, 271, 2, 5, MakeOffset)
    writeLittleTiffEntry(ref writer, 272, 2, 6, ModelOffset)
    writeLittleTiffEntry(ref writer, 274, 3, 1, 6)
    writeLittleTiffEntry(ref writer, 277, 3, 1, 1)
    writeLittleTiffEntry(ref writer, 322, 4, 1, 4)
    writeLittleTiffEntry(ref writer, 323, 4, 1, 4)
    writeLittleTiffEntry(ref writer, 324, 4, 1, TileOffset)
    writeLittleTiffEntry(ref writer, 325, 4, 1, Tile.count)
    writeLittleTiffEntry(ref writer, 0x7310, 3, 4, BlackOffset)
    writeLittleTiffEntry(ref writer, 0x7313, 8, 4, BalanceOffset)
    writeLittleTiffEntry(ref writer, 33421, 3, 2, 0x0002_0002)
    writeLittleTiffEntry(ref writer, 33422, 1, 4, 0x0201_0100)
    writeLittleTiffEntry(ref writer, 50717, 3, 1, 16_383)
    writeLittleTiffEntry(ref writer, 50719, 4, 2, OriginOffset)
    writeLittleTiffEntry(ref writer, 50720, 4, 2, SizeOffset)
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
    Swag.require(Slice.equals(Slice.asBytes(sensor.samples.toSlice()), Slice.asBytes(Samples)))

    let name = makeTempImagePath(".ARW", prefix: "swag-sony-lossless-")
    defer discard catch File.delete(name)
    expect File.writeAllBytes(name, fixture.toSlice())
    let full = expect Raw.loadPreview(name)
    Swag.require(full.image.width == 2 and full.image.height == 2 and full.orientation == 6)
    Swag.require(full.encodedBytes == Tile.count and full.format == .Developed)
    let small = expect Raw.loadPreview(name, {maxDecodedBytes: 32}, rasterSide: 1)
    Swag.require(small.image.width == 1 and small.image.height == 1 and small.orientation == 6)
    Swag.require(Slice.equals(small.image.pixels.toSlice()[0 until 3], full.image.pixels.toSlice()[3 until 3 + 3]))

    requireError(try Raw.loadPreview(name, {maxDecodedBytes: 31}, rasterSide: 1), UnsupportedFormatError)
    requireError(try Raw.decodeSonySensor(fixture.toSlice(), {maxDecodedBytes: 31}), UnsupportedFormatError)

    // Enough tiles for several tasks.
    const Side = 1024_u32
    var layout = Raw.SonySensorLayout{width: Side, height: Side, bits: 14}
    layout.tiles.tileWidth = 4
    layout.tiles.rows      = 4
    for _ in (Side / 4) * (Side / 4)
    {
        layout.tiles.ranges.add({TileOffset, Tile.count})
    }

    var mosaic: Array!{u16}
    mosaic.resize(cast(u64, Side) * Side)
    expect Raw.unpackSonySensor(fixture.toSlice(), ref layout, mosaic.toSlice())
    var isExact = true
    for sample, i in mosaic.toSlice()
    {
        isExact = isExact and sample == Samples[(i / Side % 4) * 4 + i % 4]
    }

    Swag.require(isExact)
    fixture[fixture.count - 1] = 0
    requireError(try Raw.decodeSonySensor(fixture.toSlice(), {}), InvalidFormatError)
}

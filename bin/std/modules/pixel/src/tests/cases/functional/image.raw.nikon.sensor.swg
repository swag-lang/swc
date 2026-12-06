#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func nikonSensorField(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

func nikonSensorFixture(pixels: [..] const u8, width, height, bits, compression, packing: u32, model = "COOLPIX P1000\0", sectorPadding = false)->Array!{u8}
{
    const RootOffset  = 8_u32
    const MakeOffset  = RootOffset + 2 + 17 * 12 + 4
    const Make        = "NIKON\0"
    const ModelOffset = MakeOffset + 6
    let exifOffset = ModelOffset + cast(u32, model.count)
    let noteOffset = exifOffset + 2 + 12 + 4
    const NoteSize = 10 + 8 + 2 + 12 + 4
    const Sector   = 512_u32
    let firstSample = noteOffset + NoteSize
    let pixelOffset = sectorPadding ? cast(u32, Memory.align(firstSample, Sector)) : firstSample
    let stripBytes  = sectorPadding ? Memory.align(pixels.count, Sector) : pixels.count

    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writer.writeBytes(cast([..] const u8, "II"))
    writer.writeLittleEndian(42_u16)
    writer.writeLittleEndian(RootOffset)
    writer.writeLittleEndian(17_u16)
    nikonSensorField(ref writer, 254, 4, 1, 0)
    nikonSensorField(ref writer, 256, 4, 1, width)
    nikonSensorField(ref writer, 257, 4, 1, height)
    nikonSensorField(ref writer, 258, 3, 1, bits)
    nikonSensorField(ref writer, 259, 3, 1, compression)
    nikonSensorField(ref writer, 262, 3, 1, 32803)
    nikonSensorField(ref writer, 271, 2, Make.count, MakeOffset)
    nikonSensorField(ref writer, 272, 2, cast(u32, model.count), ModelOffset)
    nikonSensorField(ref writer, 273, 4, 1, pixelOffset)
    nikonSensorField(ref writer, 274, 3, 1, 6)
    nikonSensorField(ref writer, 277, 3, 1, 1)
    nikonSensorField(ref writer, 278, 4, 1, height)
    nikonSensorField(ref writer, 279, 4, 1, cast(u32, stripBytes))
    nikonSensorField(ref writer, 284, 3, 1, 1)
    nikonSensorField(ref writer, 33421, 3, 2, 0x0002_0002)
    nikonSensorField(ref writer, 33422, 1, 4, 0x0201_0100)
    nikonSensorField(ref writer, 34665, 4, 1, exifOffset)
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(cast([..] const u8, Make))
    writer.writeBytes(cast([..] const u8, model))

    writer.writeLittleEndian(1_u16)
    nikonSensorField(ref writer, 37500, 7, NoteSize, noteOffset)
    writer.writeLittleEndian(0_u32)
    const NikonHeader: [10] u8 = ['N', 'i', 'k', 'o', 'n', 0, 2, 0, 0, 0]
    writer.writeBytes(NikonHeader)
    writer.writeBytes(cast([..] const u8, "II"))
    writer.writeLittleEndian(42_u16)
    writer.writeLittleEndian(8_u32)
    writer.writeLittleEndian(1_u16)
    nikonSensorField(ref writer, 0x0093, 3, 1, packing)
    writer.writeLittleEndian(0_u32)
    var padding: [Sector] u8
    writer.writeBytes(padding[0 until pixelOffset - firstSample])
    writer.writeBytes(pixels)
    writer.writeBytes(padding[0 until stripBytes - pixels.count])
    return #move result
}

func checkNikonSamples(sensor: *const Raw.NikonSensor, width, height: s32, bits: u32, values: [..] const u16)
{
    Swag.require(sensor.width == width and sensor.height == height and sensor.bits == bits)
    Swag.require(sensor.orientation == 6 and sensor.samples.count == values.count)
    Swag.require(sensor.cfa[0] == 0 and sensor.cfa[1] == 1 and sensor.cfa[2] == 1 and sensor.cfa[3] == 2)
    Swag.require(Memory.compare(sensor.samples.storage(), values.buffer, values.count * 2) == 0)
}

#test
{
    const Packed:  [24] u8  = [0x12, 0x01, 0x00, 0x00, 0xF2, 0xFF, 0xBC, 0x3A, 0x0B, 0xF4, 0xAF, 0x00, 0x10, 0x90, 0x50, 0x34, 0x14, 0x11, 0x87, 0x09, 0xBC, 0xA7, 0x45, 0x3F]
    const Samples: [16] u16 = [0x0000, 0x0001, 0x0123, 0x0ABC, 0x0FFF, 0x0200, 0x0AFF, 0x040B, 0x0345, 0x0090, 0x0100, 0x0987, 0x0111, 0x043F, 0x045A, 0x07BC]
    let fixture = nikonSensorFixture(Packed, 8, 2, 12, 1, 0)
    let sensor  = expect Raw.decodeNikonSensor(fixture.toSlice(), {})
    checkNikonSamples(ref sensor, 8, 2, 12, Samples)

    let name = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-nikon-mosaic-%.NRW", Guid128.random()))
    defer discard catch File.delete(name)
    expect File.writeAllBytes(name, fixture.toSlice())
    let probe = expect Raw.loadNikonSensor(name, {decodePixels: false})
    Swag.require(probe.width == 8 and probe.height == 2 and probe.samples.count == 0)
    let file = expect Raw.loadNikonSensor(name)
    checkNikonSamples(ref file, 8, 2, 12, Samples)

    var error: Swag.Error
    discard catch Raw.loadNikonSensor(name, {maxInputBytes: fixture.count - 1}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Raw.decodeNikonSensor(fixture.toSlice(), {maxDecodedBytes: 31}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Raw.decodeNikonSensor(fixture.toSlice()[0 until fixture.count - 1], {}) into error
    Swag.require(error.value() is InvalidFormatError)

    var padded = nikonSensorFixture(Packed, 8, 2, 12, 1, 0, "COOLPIX P7100\0", sectorPadding: true)
    padded[padded.count - 1] = 0xA5
    expect File.writeAllBytes(name, padded.toSlice())
    let p7100 = expect Raw.loadNikonSensor(name)
    checkNikonSamples(ref p7100, 8, 2, 12, Samples)

    discard catch Raw.decodeNikonSensor(padded.toSlice()[0 until padded.count - 1], {decodePixels: false}) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    const Packed:  [16] u8  = [0x00, 0x10, 0x00, 0x23, 0xC1, 0xAB, 0xFF, 0x0F, 0x20, 0xFF, 0xBA, 0x40, 0x33, 0x90, 0x78, 0xA5]
    const Samples: [10] u16 = [0x0000, 0x0001, 0x0123, 0x0ABC, 0x0FFF, 0x0200, 0x0AFF, 0x040B, 0x0033, 0x0789]
    let fixture = nikonSensorFixture(Packed, 10, 1, 12, 34713, 6)
    let sensor  = expect Raw.decodeNikonSensor(fixture.toSlice(), {})
    checkNikonSamples(ref sensor, 10, 1, 12, Samples)
}

#test
{
    const Packed:  [32] u8  = [0x00, 0x40, 0x00, 0x30, 0x12, 0xF3, 0x2A, 0xFF, 0x3F, 0x80, 0xF0, 0xAF, 0x2E, 0x10, 0x33, 0x40, 0xE2, 0xB1, 0x4A, 0x04, 0xC0, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5, 0xA5]
    const Samples: [12] u16 = [0x0000, 0x0001, 0x3123, 0x0ABC, 0x3FFF, 0x0200, 0x2AFF, 0x040B, 0x0033, 0x0789, 0x04AB, 0x3001]
    let fixture = nikonSensorFixture(Packed, 12, 1, 14, 34713, 10)
    let sensor  = expect Raw.decodeNikonSensor(fixture.toSlice(), {})
    checkNikonSamples(ref sensor, 12, 1, 14, Samples)

    let unsupported = nikonSensorFixture(Packed, 12, 1, 14, 34713, 8)
    var error: Swag.Error
    discard catch Raw.decodeNikonSensor(unsupported.toSlice(), {}) into error
    Swag.require(error.value() is UnsupportedFormatError)
}

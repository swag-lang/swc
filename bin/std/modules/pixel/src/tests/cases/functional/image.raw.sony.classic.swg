#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func sonyClassicField(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

#test
{
    const Packed:  [16] u8  = [0x38, 0xB1, 0x45, 0x96, 0x4D, 0x62, 0x8B, 0x2C, 0x41, 0x65, 0x8A, 0x2C, 0x9A, 0xCB, 0x14, 0x58]
    const Samples: [20] u16 = [7, 12, 10, 15, 13, 18, 16, 21, 19, 7, 22, 10, 8, 13, 11, 16, 14, 19, 17, 22]
    const RootOffset        = 8_u32
    const MakeOffset        = RootOffset + 2 + 16 * 12 + 4
    const ModelOffset       = MakeOffset + 6
    const StripOffset       = ModelOffset + 10
    var fixture: Array!{u8}
    var writer = ByteStream.openWrite(ref fixture)
    writer.writeBytes(cast([..] const u8, "II"))
    writer.writeLittleEndian(42_u16)
    writer.writeLittleEndian(RootOffset)
    writer.writeLittleEndian(16_u16)
    sonyClassicField(ref writer, 254, 4, 1, 0)
    sonyClassicField(ref writer, 256, 4, 1, 2)
    sonyClassicField(ref writer, 257, 4, 1, 2)
    sonyClassicField(ref writer, 258, 3, 1, 12)
    sonyClassicField(ref writer, 259, 3, 1, 32767)
    sonyClassicField(ref writer, 262, 3, 1, 32803)
    sonyClassicField(ref writer, 271, 2, 5, MakeOffset)
    sonyClassicField(ref writer, 272, 2, 10, ModelOffset)
    sonyClassicField(ref writer, 273, 4, 1, StripOffset)
    sonyClassicField(ref writer, 274, 3, 1, 6)
    sonyClassicField(ref writer, 277, 3, 1, 1)
    sonyClassicField(ref writer, 278, 3, 1, 2)
    sonyClassicField(ref writer, 279, 4, 1, Packed.count)
    sonyClassicField(ref writer, 284, 3, 1, 1)
    sonyClassicField(ref writer, 33421, 3, 2, 0x0002_0002)
    sonyClassicField(ref writer, 33422, 1, 4, 0x0201_0100)
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(cast([..] const u8, "SONY\0\0"))
    writer.writeBytes(cast([..] const u8, "DSLR-A330\0"))
    writer.writeBytes(Packed)

    let sensor = expect Raw.decodeSonySensor(fixture.toSlice(), {})
    Swag.require(sensor.width == 2 and sensor.height == 10 and sensor.bits == 12 and sensor.orientation == 6)
    Swag.require(sensor.samples.count == 20)
    Swag.require(Memory.compare(sensor.samples.storage(), Samples.buffer, #sizeof(Samples)) == 0)

    var error: Swag.Error
    discard catch Raw.decodeSonySensor(fixture.toSlice(), {maxDecodedBytes: 39}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Raw.decodeSonySensor(fixture.toSlice()[0 until fixture.count - 1], {}) into error
    Swag.require(error.value() is InvalidFormatError)
}

#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func writeEpsonSensorEntry(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeBigEndian(tag)
    writer.writeBigEndian(kind)
    writer.writeBigEndian(count)
    writer.writeBigEndian(value)
}

func epsonSample(index: u32)->u16 => cast(u16, ((index * 473) ^ ((index / 20) * 991)) & 4095)

func epsonSensorFixture(cfa: u32 = 0x0201_0100, stripBytes: u32 = 32)->Array!{u8}
{
    const Make        = "SEIKO EPSON CORP.\0"
    const Start       = 50_u32
    const Sensor      = Start + Make.count
    const Strips      = Sensor + 2 + 13 * 12 + 4
    const Lengths     = Strips + 8
    const FirstStrip  = Lengths + 8
    const SecondStrip = FirstStrip + 64 + 4
    var buffer: #returntype
    var writer = ByteStream.openWrite(ref buffer)
    writer.writeBigEndian(0x4D4D_u16)
    writer.writeBigEndian(42_u16)
    writer.writeBigEndian(8_u32)
    writer.writeBigEndian(3_u16)
    writeEpsonSensorEntry(ref writer, 271, 2, Make.count, Start)
    writeEpsonSensorEntry(ref writer, 274, 3, 1, 6 << 16)
    writeEpsonSensorEntry(ref writer, 330, 4, 1, Sensor)
    writer.writeBigEndian(0_u32)
    writer.writeBytes(cast([..] const u8, Make))

    writer.writeBigEndian(13_u16)
    writeEpsonSensorEntry(ref writer, 254, 4, 1, 0)
    writeEpsonSensorEntry(ref writer, 256, 4, 1, 20)
    writeEpsonSensorEntry(ref writer, 257, 4, 1, 3)
    writeEpsonSensorEntry(ref writer, 258, 3, 1, 12 << 16)
    writeEpsonSensorEntry(ref writer, 259, 3, 1, 32769 << 16)
    writeEpsonSensorEntry(ref writer, 262, 3, 1, 32803 << 16)
    writeEpsonSensorEntry(ref writer, 273, 4, 2, Strips)
    writeEpsonSensorEntry(ref writer, 277, 3, 1, 1 << 16)
    writeEpsonSensorEntry(ref writer, 278, 4, 1, 2)
    writeEpsonSensorEntry(ref writer, 279, 4, 2, Lengths)
    writeEpsonSensorEntry(ref writer, 284, 3, 1, 1 << 16)
    writeEpsonSensorEntry(ref writer, 33421, 3, 2, 0x0002_0002)
    writeEpsonSensorEntry(ref writer, 33422, 1, 4, cfa)
    writer.writeBigEndian(0_u32)

    writer.writeBigEndian(FirstStrip)
    writer.writeBigEndian(SecondStrip)
    writer.writeBigEndian(64_u32)
    writer.writeBigEndian(stripBytes)
    for row in 3_u32
    {
        if row == 2
        {
            writer.writeBigEndian(0xFFFF_FFFF_u32)
        }

        for group in 2_u32
        {
            for pair in 5_u32
            {
                let index = row * 20 + group * 10 + pair * 2
                let left  = epsonSample(index)
                let right = epsonSample(index + 1)
                writer.writeBigEndian(cast(u8, left >> 4))
                writer.writeBigEndian(cast(u8, ((left & 15) << 4) | (right >> 8)))
                writer.writeBigEndian(cast(u8, right & 255))
            }

            writer.writeBigEndian(0xFA_u8)
        }
    }

    return #move buffer
}

#test
{
    let bytes = epsonSensorFixture()
    let path  = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-sensor-%.ERF", Guid128.random()))
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())
    let sensor = expect Raw.loadEpsonSensor(path)
    Swag.require(sensor.width == 20 and sensor.height == 3 and sensor.bits == 12 and sensor.orientation == 6)
    Swag.require(sensor.cfa[0] == 2 and sensor.cfa[1] == 1 and sensor.cfa[2] == 1 and sensor.cfa[3] == 0)
    Swag.require(sensor.samples.count == 60)
    for index in 60_u32
    {
        Swag.require(sensor.samples[index] == epsonSample(index))
    }

    let probe = expect Raw.loadEpsonSensor(path, {decodePixels: false})
    Swag.require(probe.width == sensor.width and probe.height == sensor.height and probe.samples.isEmpty())
}

#test
{
    let bytes = epsonSensorFixture()
    var outcome: Swag.Error
    discard catch Raw.decodeEpsonSensor(bytes.toSlice(), {maxDecodedBytes: 119}) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    discard catch Raw.decodeEpsonSensor(bytes.toSlice(), {maxPixels: 59}) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    discard catch Raw.decodeEpsonSensor(bytes.toSlice(), {maxInputBytes: bytes.count - 1}) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
    discard catch Raw.decodeEpsonSensor(bytes.toSlice()[until bytes.count - 1], {decodePixels: false}) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    let badLength = epsonSensorFixture(stripBytes: 31)
    discard catch Raw.decodeEpsonSensor(badLength.toSlice(), {}) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
    let badBayer = epsonSensorFixture(cfa: 0x0001_0201)
    discard catch Raw.decodeEpsonSensor(badBayer.toSlice(), {}) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

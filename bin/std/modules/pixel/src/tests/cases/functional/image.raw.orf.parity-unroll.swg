#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

func writeOrfParityEntry(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

func makeOrfParityOddWidthFixture()->Array!{u8}
{
    const Entries    = 14_u16
    const Make       = 182_u32
    const Model      = Make + 8
    const Exif       = Model + 8
    const Pattern    = Exif + 18
    const Strip      = Pattern + 8
    const StripBytes = 13_u32

    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeLittleEndian(0x4949_u16)
    writer.writeLittleEndian(0x4F52_u16)
    writer.writeLittleEndian(8_u32)
    writer.writeLittleEndian(Entries)
    writeOrfParityEntry(ref writer, 256, 4, 1, 3)
    writeOrfParityEntry(ref writer, 257, 4, 1, 2)
    writeOrfParityEntry(ref writer, 258, 3, 1, 16)
    writeOrfParityEntry(ref writer, 259, 3, 1, 1)
    writeOrfParityEntry(ref writer, 262, 3, 1, 1)
    writeOrfParityEntry(ref writer, 271, 2, 8, Make)
    writeOrfParityEntry(ref writer, 272, 2, 5, Model)
    writeOrfParityEntry(ref writer, 273, 4, 1, Strip)
    writeOrfParityEntry(ref writer, 274, 3, 1, 1)
    writeOrfParityEntry(ref writer, 277, 3, 1, 1)
    writeOrfParityEntry(ref writer, 278, 4, 1, 2)
    writeOrfParityEntry(ref writer, 279, 4, 1, StripBytes)
    writeOrfParityEntry(ref writer, 284, 3, 1, 1)
    writeOrfParityEntry(ref writer, 34665, 4, 1, Exif)
    writer.writeLittleEndian(0_u32)
    const MakeText:  [8] u8 = ['O', 'L', 'Y', 'M', 'P', 'U', 'S', 0]
    const ModelText: [8] u8 = ['O', 'M', '-', '1', 0, 0, 0, 0]
    writer.writeBytes(MakeText)
    writer.writeBytes(ModelText)
    writer.writeLittleEndian(1_u16)
    writeOrfParityEntry(ref writer, 0xA302, 7, 8, Pattern)
    writer.writeLittleEndian(0_u32)
    const Bayer: [8] u8 = [2, 0, 2, 0, 0, 1, 1, 2]
    writer.writeBytes(Bayer)
    for 13
    {
        writer.writeLittleEndian(0_u8)
    }

    // Six zero residuals use the 8-bit codeword used by the even-width ORF fixture.
    for sample in 6_u32
    {
        let bit = sample * 8 + 3
        let at  = Strip + 7 + (bit >> 3)
        bytes[at] |= cast(u8, 1 << (7 - (bit & 7)))
    }

    return #move bytes
}

#test
{
    let bytes = makeOrfParityOddWidthFixture()
    let path  = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-orf-parity-odd-%.orf", Guid128.random()))
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())

    let sensor = expect Raw.loadOlympusSensor(path)
    Swag.require(sensor.width == 3 and sensor.height == 2 and sensor.samples.count == 6)
    for sample in sensor.samples.toSlice()
    {
        Swag.require(sample == 0)
    }
}

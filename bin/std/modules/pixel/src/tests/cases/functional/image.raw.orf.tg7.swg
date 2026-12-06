#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func writeTg7OrfEntry(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

func makeTg7OrfSensorFixture()->Array!{u8}
{
    const Entries    = 14_u16
    const Make       = 182_u32
    const Model      = Make + 21
    const Exif       = Model + 5
    const Pattern    = Exif + 18
    const Strip      = Pattern + 8
    const StripBytes = 25_u32

    var bytes: Array!{u8}
    var writer = ByteStream.openWrite(ref bytes)
    writer.writeLittleEndian(0x4949_u16)
    writer.writeLittleEndian(0x4F52_u16)     // IIRO, the standard Olympus RAW magic.
    writer.writeLittleEndian(8_u32)
    writer.writeLittleEndian(Entries)
    writeTg7OrfEntry(ref writer, 256, 4, 1, 4)
    writeTg7OrfEntry(ref writer, 257, 4, 1, 4)
    writeTg7OrfEntry(ref writer, 258, 3, 1, 16)
    writeTg7OrfEntry(ref writer, 259, 3, 1, 1)
    writeTg7OrfEntry(ref writer, 262, 3, 1, 1)
    writeTg7OrfEntry(ref writer, 271, 2, 21, Make)
    writeTg7OrfEntry(ref writer, 272, 2, 5, Model)
    writeTg7OrfEntry(ref writer, 273, 4, 1, Strip)
    writeTg7OrfEntry(ref writer, 274, 3, 1, 1)
    writeTg7OrfEntry(ref writer, 277, 3, 1, 1)
    writeTg7OrfEntry(ref writer, 278, 4, 1, 4)
    writeTg7OrfEntry(ref writer, 279, 4, 1, StripBytes)
    writeTg7OrfEntry(ref writer, 284, 3, 1, 1)
    writeTg7OrfEntry(ref writer, 34665, 4, 1, Exif)
    writer.writeLittleEndian(0_u32)

    const MakeText: [21] u8 = ['O', 'M', ' ', 'D', 'i', 'g', 'i', 't', 'a', 'l', ' ',
                               'S', 'o', 'l', 'u', 't', 'i', 'o', 'n', 's', 0]
    const ModelText: [5] u8 = ['T', 'G', '-', '7', 0]
    writer.writeBytes(MakeText)
    writer.writeBytes(ModelText)
    writer.writeLittleEndian(1_u16)
    writeTg7OrfEntry(ref writer, 0xA302, 7, 8, Pattern)
    writer.writeLittleEndian(0_u32)
    const Bayer: [8] u8 = [2, 0, 2, 0, 0, 1, 1, 2]
    writer.writeBytes(Bayer)
    for 25
    {
        writer.writeLittleEndian(0_u8)
    }

    // Each zero sample is sign=000, Huffman symbol 0 (code 1), payload=0000.
    for sample in 16_u32
    {
        let bit = sample * 8 + 3
        let at  = Strip + 7 + (bit >> 3)
        bytes[at] |= cast(u8, 1 << (7 - (bit & 7)))
    }

    return #move bytes
}

#test
{
    let bytes = makeTg7OrfSensorFixture()
    let path  = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-tg7-sensor-%.orf", Guid128.random()))
    defer discard catch File.delete(path)
    expect File.writeAllBytes(path, bytes.toSlice())

    let probe = expect Raw.loadOlympusSensor(path, {decodePixels: false})
    Swag.require(probe.width == 4 and probe.height == 4 and probe.bits == 12)
    Swag.require(probe.cfa == [0_u8, 1, 1, 2] and probe.samples.count == 0)
    let sensor = expect Raw.loadOlympusSensor(path)
    Swag.require(sensor.samples.count == 16)
    for sample in sensor.samples.toSlice()
    {
        Swag.require(sample == 0)
    }
}

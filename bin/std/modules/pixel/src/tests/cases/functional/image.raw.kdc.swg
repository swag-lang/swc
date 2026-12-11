#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

func writeKdcNumber(bytes: [..] u8, offset, size: u64, value: u32, littleEndian: bool)
{
    for index in size
    {
        let shift = (littleEndian ? index : size - 1 - index) * 8
        bytes[offset + index] = cast(u8, (value >> shift) & 255)
    }
}

const SmallKdcPixels: [6] u8 = [255, 0, 0, 0, 255, 0]

func makeKdcPreview(jpeg: [..] const u8)->Array!{u8}
{
    const Ifd           = 8_u32
    const Count         = 14_u32
    const ChannelBits   = Ifd + 2 + Count * 12 + 4
    const MakeOffset    = ChannelBits + 6
    const Make: [22] u8 = ['E', 'a', 's', 't', 'm', 'a', 'n', ' ', 'K', 'o', 'd', 'a', 'k', ' ', 'C', 'o', 'm', 'p', 'a', 'n', 'y', 0]
    const PreviewData   = MakeOffset + 22

    let little      = jpeg.count != 0
    let pixels      = little ? jpeg : SmallKdcPixels
    let length      = cast(u32, pixels.count)
    let offsets     = PreviewData
    let compression = little ? 7_u32 : 1_u32
    let photometric = little ? 6_u32 : 2_u32
    let fields: [Count][4] u32 = [[254, 4, 1, 1], [256, 4, 1, 2], [257, 4, 1, 1], [258, 3, 3, ChannelBits],
                                  [259, 3, 1, compression], [262, 3, 1, photometric], [271, 2, Make.count, MakeOffset],
                                  [273, 4, 1, offsets], [274, 3, 1, 6], [277, 3, 1, 3], [278, 4, 1, 1],
                                  [279, 4, 1, length], [513, 4, 1, little ? PreviewData : 0_u32],
                                  [514, 4, 1, little ? length : 0_u32]]
    var result: #returntype
    result.resize(PreviewData + length)
    let bytes = result.toSlice()
    writeKdcNumber(bytes, 0, 2, little ? 0x4949_u32 : 0x4D4D_u32, little)
    writeKdcNumber(bytes, 2, 2, 42, little)
    writeKdcNumber(bytes, 4, 4, Ifd, little)
    writeKdcNumber(bytes, Ifd, 2, Count, little)
    for field, index in fields
    {
        let at = Ifd + 2 + index * 12
        writeKdcNumber(bytes, at, 2, field[0], little)
        writeKdcNumber(bytes, at + 2, 2, field[1], little)
        writeKdcNumber(bytes, at + 4, 4, field[2], little)
        writeKdcNumber(bytes, at + 8, field[1] == 3 and field[2] == 1 ? 2 : 4, field[3], little)
    }

    for channel in 3
    {
        writeKdcNumber(bytes, ChannelBits + channel * 2, 2, 8, little)
    }

    Memory.copy(result.storage() + MakeOffset, Make.buffer, Make.count)
    Memory.copy(result.storage() + PreviewData, pixels.buffer, pixels.count)
    return #move result
}

#test
{
    let name = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-kodak-%.KDC", Guid128.random()))
    defer discard catch File.delete(name)
    let jpeg = expect File.readAllBytes(getTestFixturePath("h2v1.jpg"))
    let raw  = makeKdcPreview(jpeg.toSlice()[until 0])
    expect File.writeAllBytes(name, raw.toSlice())
    let rgb = expect Raw.loadPreview(name)
    Swag.require(rgb.format == .TiffRgb and rgb.orientation == 6 and rgb.encodedBytes == SmallKdcPixels.count)
    Swag.require(rgb.image.width == 2 and rgb.image.height == 1 and rgb.image.pixelFormat == .RGB8)
    Swag.require(Memory.compare(rgb.image.pixels.storage(), SmallKdcPixels.buffer, SmallKdcPixels.count) == 0)

    let file = makeKdcPreview(jpeg.toSlice())
    expect File.writeAllBytes(name, file.toSlice())
    let decoded = expect Raw.loadPreview(name)
    let direct  = expect Image.decode("preview.jpg", jpeg.toSlice())
    Swag.require(decoded.format == .JPEG and decoded.orientation == 6 and decoded.encodedBytes == jpeg.count)
    Swag.require(decoded.image.width == direct.width and decoded.image.height == direct.height)
    Swag.require(decoded.image.pixelFormat == direct.pixelFormat and decoded.image.byteCount == direct.byteCount)
    Swag.require(Memory.compare(decoded.image.pixels.storage(), direct.pixels.storage(), direct.byteCount) == 0)
}

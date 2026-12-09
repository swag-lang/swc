#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

const FirstIfd   = 64_u32
const SecondIfd  = 256_u32
const SampleBits = 208_u32
const PixelStrip = 224_u32
const ThumbStrip = 416_u32

func putIiqNumber(bytes: [..] u8, offset, size: u64, value: u32, littleEndian: bool)
{
    for index in size
    {
        let shift = (littleEndian ? index : size - index - 1) * 8
        bytes[offset + index] = cast(u8, (value >> shift) & 255)
    }
}

func writeIiqDirectory(bytes: [..] u8, directory, next, width, height, strip: u32, littleEndian: bool)
{
    const Count = 11_u32
    let fields: [Count] [4] u32 = [[254, 4, 1, 0], [256, 4, 1, width], [257, 4, 1, height], [258, 3, 3, SampleBits],
                                   [259, 3, 1, 1], [262, 3, 1, 2], [273, 4, 1, strip], [277, 3, 1, 3], [278, 4, 1, height],
                                   [279, 4, 1, width * height * 3], [284, 3, 1, 1]]
    putIiqNumber(bytes, directory, 2, Count, littleEndian)
    for field, index in fields
    {
        let offset = directory + 2 + index * 12
        putIiqNumber(bytes, offset, 2, field[0], littleEndian)
        putIiqNumber(bytes, offset + 2, 2, field[1], littleEndian)
        putIiqNumber(bytes, offset + 4, 4, field[2], littleEndian)
        let inlineShort = field[1] == 3 and field[2] == 1
        putIiqNumber(bytes, offset + 8, inlineShort ? 2 : 4, field[3], littleEndian)
    }

    putIiqNumber(bytes, directory + 2 + Count * 12, 4, next, littleEndian)
}

func iiqFixture(littleEndian: bool, firstStrip = PixelStrip)->Array!{u8}
{
    var result: #returntype
    result.resize(ThumbStrip + 3)
    let bytes = result.toSlice()
    putIiqNumber(bytes, 0, 2, littleEndian ? 0x4949_u32 : 0x4D4D_u32, littleEndian)
    putIiqNumber(bytes, 2, 2, 42, littleEndian)
    putIiqNumber(bytes, 4, 4, FirstIfd, littleEndian)
    putIiqNumber(bytes, 8, 4, littleEndian ? 0x49494949_u32 : 0x4D4D4D4D_u32, littleEndian)
    putIiqNumber(bytes, 12, 4, 0x52617743, littleEndian)

    // The camera directory offset is relative to the inner header starting at byte 8.
    putIiqNumber(bytes, 16, 4, 12, littleEndian)
    putIiqNumber(bytes, 20, 4, 1, littleEndian)
    putIiqNumber(bytes, 28, 4, 0x0100, littleEndian)
    putIiqNumber(bytes, 32, 4, 4, littleEndian)
    putIiqNumber(bytes, 36, 4, 4, littleEndian)
    putIiqNumber(bytes, 40, 4, 1, littleEndian)

    writeIiqDirectory(bytes, FirstIfd, SecondIfd, 2, 2, firstStrip, littleEndian)
    writeIiqDirectory(bytes, SecondIfd, 0, 1, 1, ThumbStrip, littleEndian)
    for sample in 3
    {
        putIiqNumber(bytes, SampleBits + sample * 2, 2, 8, littleEndian)
    }

    const Pixels: [12] u8 = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0]
    Memory.copy(result.storage() + PixelStrip, Pixels.buffer, Pixels.count)
    return #move result
}

#test
{
    let name = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-phase-one-%.IIQ", Guid128.random()))
    defer discard catch File.delete(name)
    for littleEndian in [true, false]
    {
        let fixture = iiqFixture(littleEndian)
        expect File.writeAllBytes(name, fixture.toSlice())
        let main = expect Raw.loadPreview(name)
        Swag.require(main.format == .TiffRgb and main.orientation == 6 and main.encodedBytes == 12)
        Swag.require(main.image.width == 2 and main.image.height == 2 and main.image.pixelFormat == .RGB8)
        const BottomUpPixels: [12] u8 = [0, 0, 255, 255, 255, 0, 255, 0, 0, 0, 255, 0]
        Swag.require(Memory.compare(main.image.pixels.storage(), BottomUpPixels.buffer, BottomUpPixels.count) == 0)

        let thumb = expect Raw.loadPreview(name, preferredSide: 1)
        Swag.require(thumb.format == .TiffRgb and thumb.orientation == 6 and thumb.encodedBytes == 3)
        Swag.require(thumb.image.width == 1 and thumb.image.height == 1)
    }
}

#test
{
    let name = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-phase-one-fallback-%.IIQ", Guid128.random()))
    defer discard catch File.delete(name)
    var fixture = iiqFixture(true, firstStrip: Swag.U32.Max)
    expect File.writeAllBytes(name, fixture.toSlice())
    let preview = expect Raw.loadPreview(name)
    Swag.require(preview.image.width == 1 and preview.image.height == 1)

    let overlapsHeader = iiqFixture(true, firstStrip: 8)
    expect File.writeAllBytes(name, overlapsHeader.toSlice())
    let fallback = expect Raw.loadPreview(name)
    Swag.require(fallback.image.width == 1 and fallback.image.height == 1)

    fixture.toSlice()[12] = 0
    fixture.toSlice()[13] = 0
    var outcome: Swag.Error
    expect File.writeAllBytes(name, fixture.toSlice())
    discard catch Raw.loadPreview(name) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

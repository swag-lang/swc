#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

const FirstIfd   = 64_u32
const SecondIfd  = 256_u32
const SampleBits = 208_u32
const PixelStrip = 224_u32
const ThumbStrip = 416_u32

func writeIiqDirectory(bytes: [..] u8, directory, next, width, height, strip: u32, littleEndian: bool)
{
    let fields: [11] [4] u32 = [[254, 4, 1, 0], [256, 4, 1, width], [257, 4, 1, height], [258, 3, 3, SampleBits],
                                [259, 3, 1, 1], [262, 3, 1, 2], [273, 4, 1, strip], [277, 3, 1, 3], [278, 4, 1, height],
                                [279, 4, 1, width * height * 3], [284, 3, 1, 1]]
    putTiffDirectory(bytes, directory, fields, next, littleEndian)
}

func iiqFixture(littleEndian: bool, firstStrip = PixelStrip)->Array!{u8}
{
    var result: #returntype
    result.resize(ThumbStrip + 3)
    let bytes = result.toSlice()
    putTiffNumber(bytes, 0, 2, littleEndian ? 0x4949_u32 : 0x4D4D_u32, littleEndian)
    putTiffNumber(bytes, 2, 2, 42, littleEndian)
    putTiffNumber(bytes, 4, 4, FirstIfd, littleEndian)
    putTiffNumber(bytes, 8, 4, littleEndian ? 0x49494949_u32 : 0x4D4D4D4D_u32, littleEndian)
    putTiffNumber(bytes, 12, 4, 0x52617743, littleEndian)

    // The camera directory offset is relative to the inner header starting at byte 8.
    putTiffNumber(bytes, 16, 4, 12, littleEndian)
    putTiffNumber(bytes, 20, 4, 1, littleEndian)
    putTiffNumber(bytes, 28, 4, 0x0100, littleEndian)
    putTiffNumber(bytes, 32, 4, 4, littleEndian)
    putTiffNumber(bytes, 36, 4, 4, littleEndian)
    putTiffNumber(bytes, 40, 4, 1, littleEndian)

    writeIiqDirectory(bytes, FirstIfd, SecondIfd, 2, 2, firstStrip, littleEndian)
    writeIiqDirectory(bytes, SecondIfd, 0, 1, 1, ThumbStrip, littleEndian)
    for sample in 3
    {
        putTiffNumber(bytes, SampleBits + sample * 2, 2, 8, littleEndian)
    }

    const Pixels: [12] u8 = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0]
    Slice.copy(result.toSlice()[PixelStrip until PixelStrip + Pixels.count], Pixels)
    return #move result
}

#test
{
    let name = makeTempImagePath(".IIQ", prefix: "swag-phase-one-")
    defer discard catch File.delete(name)
    for littleEndian in [true, false]
    {
        let fixture = iiqFixture(littleEndian)
        expect File.writeAllBytes(name, fixture.toSlice())
        let main = expect Raw.loadPreview(name)
        Swag.require(main.format == .TiffRgb and main.orientation == 6 and main.encodedBytes == 12)
        Swag.require(main.image.width == 2 and main.image.height == 2 and main.image.pixelFormat == .RGB8)
        const BottomUpPixels: [12] u8 = [0, 0, 255, 255, 255, 0, 255, 0, 0, 0, 255, 0]
        Swag.require(Slice.equals(main.image.pixels.toSlice(), BottomUpPixels))

        let thumb = expect Raw.loadPreview(name, preferredSide: 1)
        Swag.require(thumb.format == .TiffRgb and thumb.orientation == 6 and thumb.encodedBytes == 3)
        Swag.require(thumb.image.width == 1 and thumb.image.height == 1)
    }
}

#test
{
    let name = makeTempImagePath(".IIQ", prefix: "swag-phase-one-fallback-")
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
    expect File.writeAllBytes(name, fixture.toSlice())
    requireError(try Raw.loadPreview(name), UnsupportedFormatError)
}

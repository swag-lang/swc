#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

const DngPreviewIfd = 8_u32
const DngSensorIfd  = 208_u32
const DngTopStrip   = 544_u32
const DngLowerStrip = 512_u32

func putDngPreviewInteger(bytes: [..] u8, offset, size: u64, value: u32, littleEndian: bool)
{
    for index in size
    {
        let shift = (littleEndian ? index : size - index - 1) * 8
        bytes[offset + index] = cast(u8, (value >> shift) & 255)
    }
}

func writeDngPreviewDirectory(bytes: [..] u8, offset: u64, entries: [..] const ([4] u32), littleEndian: bool)
{
    putDngPreviewInteger(bytes, offset, 2, cast(u32, entries.count), littleEndian)
    for entry, index in entries
    {
        let field = offset + 2 + index * 12
        putDngPreviewInteger(bytes, field, 2, entry[0], littleEndian)
        putDngPreviewInteger(bytes, field + 2, 2, entry[1], littleEndian)
        putDngPreviewInteger(bytes, field + 4, 4, entry[2], littleEndian)
        let inlineShort = entry[1] == 3 and entry[2] == 1
        putDngPreviewInteger(bytes, field + 8, inlineShort ? 2 : 4, entry[3], littleEndian)
    }
}

func dngTiffPreviewFixture(littleEndian: bool, colorSpace = 2_u32, topStrip = DngTopStrip)->Array!{u8}
{
    const BitsPerSample = 400_u32
    const StripOffsets  = 408_u32
    const StripLengths  = 416_u32
    const SensorPixels  = 448_u32
    var result: #returntype
    result.resize(576)
    let bytes = result.toSlice()
    bytes[0] = littleEndian ? 0x49_u8 : 0x4D_u8
    bytes[1] = bytes[0]
    putDngPreviewInteger(bytes, 2, 2, 42, littleEndian)
    putDngPreviewInteger(bytes, 4, 4, DngPreviewIfd, littleEndian)
    let version            = littleEndian ? 0x00000401_u32 : 0x01040000_u32
    let backwardVersion    = littleEndian ? 1_u32 : 0x01000000_u32
    let root: [16] [4] u32 = [[254, 4, 1, 1], [256, 4, 1, 3], [257, 4, 1, 2], [258, 3, 3, BitsPerSample],
                              [259, 3, 1, 1], [262, 3, 1, 2], [273, 4, 2, StripOffsets], [274, 3, 1, 6],
                              [277, 3, 1, 3], [278, 4, 1, 1], [279, 4, 2, StripLengths], [284, 3, 1, 1],
                              [330, 4, 1, DngSensorIfd], [50706, 1, 4, version], [50707, 1, 4, backwardVersion],
                              [50970, 4, 1, colorSpace]]
    writeDngPreviewDirectory(bytes, DngPreviewIfd, root, littleEndian)

    // The full-resolution directory is a Bayer mosaic, so it cannot be selected as a rendered preview.
    let pattern = littleEndian ? 0x02010100_u32 : 0x00010102_u32
    let sensor: [13] [4] u32 = [[254, 4, 1, 0], [256, 4, 1, 4], [257, 4, 1, 4], [258, 3, 1, 16],
                                [259, 3, 1, 1], [262, 3, 1, 32803], [273, 4, 1, SensorPixels], [277, 3, 1, 1],
                                [278, 4, 1, 4], [279, 4, 1, 32], [33421, 3, 2, 0x00020002], [33422, 1, 4, pattern],
                                [50717, 4, 1, 1023]]
    writeDngPreviewDirectory(bytes, DngSensorIfd, sensor, littleEndian)
    for sample in 16
    {
        putDngPreviewInteger(bytes, SensorPixels + sample * 2, 2, 16 + cast(u32, sample) * 56, littleEndian)
    }

    for channel in 3
    {
        putDngPreviewInteger(bytes, BitsPerSample + channel * 2, 2, 8, littleEndian)
    }

    putDngPreviewInteger(bytes, StripOffsets, 4, topStrip, littleEndian)
    putDngPreviewInteger(bytes, StripOffsets + 4, 4, DngLowerStrip, littleEndian)
    putDngPreviewInteger(bytes, StripLengths, 4, 9, littleEndian)
    putDngPreviewInteger(bytes, StripLengths + 4, 4, 9, littleEndian)
    const Top:   [9] u8 = [255, 0, 0, 0, 255, 0, 0, 0, 255]
    const Lower: [9] u8 = [255, 255, 0, 255, 0, 255, 0, 255, 255]
    Memory.copy(result.storage() + DngTopStrip, Top.buffer, Top.count)
    Memory.copy(result.storage() + DngLowerStrip, Lower.buffer, Lower.count)
    return #move result
}

func inspectDngPreviewFixture(bytes: [..] const u8, directory: u32, littleEndian: bool)->Raw.TiffRgbPreview fail
{
    var reader      = Raw.Reader{bytes: bytes, littleEndian: littleEndian}
    let fields      = try reader.readDirectory(directory)
    let orientation = try reader.orientationOf(fields)
    return try Raw.inspectReducedTiffRgbPreview(ref reader, ref fields, directory, orientation)
}

#test
{
    let name = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-dng-rgb-%.dng", Guid128.random()))
    defer discard catch File.delete(name)
    for littleEndian in [true, false]
    {
        let fixture = dngTiffPreviewFixture(littleEndian)
        let bytes   = fixture.toSlice()
        let preview = expect inspectDngPreviewFixture(bytes, DngPreviewIfd, littleEndian)
        Swag.require(preview.width == 3 and preview.height == 2 and preview.encodedBytes == 18)
        Swag.require(preview.orientation == 6)
        let sensor = expect inspectDngPreviewFixture(bytes, DngSensorIfd, littleEndian)
        Swag.require(not sensor.directory)

        let image = expect Raw.decodeTiffRgbPreview(bytes, preview, {})
        Swag.require(image.width == 3 and image.height == 2 and image.pixelFormat == .RGB8)
        const BottomUpColors: [18] u8 = [255, 255, 0, 255, 0, 255, 0, 255, 255, 255, 0, 0, 0, 255, 0, 0, 0, 255]
        Swag.require(Memory.compare(image.pixels.storage(), BottomUpColors.buffer, BottomUpColors.count) == 0)
        expect File.writeAllBytes(name, bytes)
        let opened = expect Raw.loadPreview(name)
        Swag.require(opened.format == .TiffRgb and opened.orientation == 6 and opened.encodedBytes == 18)
        Swag.require(opened.image.width == 3 and opened.image.height == 2)
        Swag.require(Memory.compare(opened.image.pixels.storage(), BottomUpColors.buffer, BottomUpColors.count) == 0)
        let geometry = expect Raw.decodeTiffRgbPreview(bytes, preview, {decodePixels: false})
        Swag.require(geometry.width == 3 and geometry.height == 2 and geometry.pixels.isEmpty())
        var rejected = false
        discard catch Raw.decodeTiffRgbPreview(bytes, preview, {maxPixels: 5}) as e
        {
            Swag.require(e is UnsupportedFormatError)
            rejected = true
        }

        Swag.require(rejected)
    }
}

#test
{
    let adobeRgb    = dngTiffPreviewFixture(true, colorSpace: 3)
    let unsupported = expect inspectDngPreviewFixture(adobeRgb.toSlice(), DngPreviewIfd, true)
    Swag.require(not unsupported.directory)

    let truncated = dngTiffPreviewFixture(false, topStrip: 570)
    var rejected  = false
    discard catch inspectDngPreviewFixture(truncated.toSlice(), DngPreviewIfd, false) as e
    {
        Swag.require(e is InvalidFormatError)
        rejected = true
    }

    Swag.require(rejected)
}

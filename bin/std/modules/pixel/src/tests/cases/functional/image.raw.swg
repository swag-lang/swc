#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func rawPutNumber(bytes: [..] u8, offset, size: u64, value: u32, littleEndian: bool)
{
    for index in size
    {
        let shift = (littleEndian ? index : size - index - 1) * 8
        bytes[offset + index] = cast(u8, (value >> shift) & 255)
    }
}

func rawPutDirectory(bytes: [..] u8, offset: u64, entries: const [..] [4] u32, next: u32, littleEndian: bool)
{
    rawPutNumber(bytes, offset, 2, cast(u32, entries.count), littleEndian)
    for entry, index in entries
    {
        let field = offset + 2 + index * 12
        rawPutNumber(bytes, field, 2, entry[0], littleEndian)
        rawPutNumber(bytes, field + 2, 2, entry[1], littleEndian)
        rawPutNumber(bytes, field + 4, 4, entry[2], littleEndian)
        if entry[1] == 3 and entry[2] == 1
        {
            rawPutNumber(bytes, field + 8, 2, entry[3], littleEndian)
        }
        else
        {
            rawPutNumber(bytes, field + 8, 4, entry[3], littleEndian)
        }
    }

    rawPutNumber(bytes, offset + 2 + entries.count * 12, 4, next, littleEndian)
}

func rawPreviewFixture(large, small: const [..] u8, littleEndian: bool)->Array!{u8}
{
    const LargeOffset = 192_u32
    let largeLength = cast(u32, large.count)
    let smallLength = cast(u32, small.count)
    let smallOffset = LargeOffset + largeLength
    let firstStrip  = largeLength / 2
    var result: #returntype
    result.resize(LargeOffset)
    let header = result.toSlice()
    header[0] = littleEndian ? 0x49_u8 : 0x4D_u8
    header[1] = header[0]
    rawPutNumber(header, 2, 2, 42, littleEndian)
    rawPutNumber(header, 4, 4, 8, littleEndian)
    let version = littleEndian ? 1_u32 : 0x01000000_u32
    let root: [3] [4] u32 = [[274, 3, 1, 6], [330, 13, 1, 64], [50706, 1, 4, version]]
    let sub:  [3] [4] u32 = [[259, 3, 1, 7], [273, 4, 2, 164], [279, 4, 2, 172]]
    let next: [3] [4] u32 = [[274, 3, 1, 8], [513, 4, 1, smallOffset], [514, 4, 1, smallLength]]
    rawPutDirectory(header, 8, root, 112, littleEndian)
    rawPutDirectory(header, 64, sub, 0, littleEndian)
    rawPutDirectory(header, 112, next, 0, littleEndian)
    rawPutNumber(header, 164, 4, LargeOffset, littleEndian)
    rawPutNumber(header, 168, 4, LargeOffset + firstStrip, littleEndian)
    rawPutNumber(header, 172, 4, firstStrip, littleEndian)
    rawPutNumber(header, 176, 4, largeLength - firstStrip, littleEndian)
    result.add(large)
    result.add(small)
    return #move result
}

func requireSameRawPixels(preview, reference: Image)
{
    Swag.require(preview.width == reference.width and preview.height == reference.height)
    Swag.require(preview.pixelFormat == reference.pixelFormat and preview.pixels.count == reference.pixels.count)
    Swag.require(Memory.compare(preview.pixels.storage(), reference.pixels.storage(), reference.pixels.count) == 0)
}

#test
{
    for name in ["camera.Cr2", "camera.NeF", "camera.ArW", "camera.DnG"]
    {
        Swag.require(Raw.matchesFileName(name) and Image.canLoad(name))
    }

    Swag.require(not Raw.matchesFileName("ordinary.tiff"))
    let large    = expect File.readAllBytes(getTestDataPath("h2v2.jpg"))
    let small    = expect File.readAllBytes(getTestDataPath("pillow-gray-1x1.jpg"))
    let main     = expect Image.decode("main.jpg", large.toSlice())
    let thumb    = expect Image.decode("thumb.jpg", small.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-raw-%.DnG", Guid128.random()))
    defer discard catch File.delete(fileName)

    for littleEndian in [true, false]
    {
        let raw = rawPreviewFixture(large.toSlice(), small.toSlice(), littleEndian)
        expect File.writeAllBytes(fileName, raw.toSlice())
        let decoded = expect Image.decode("camera.DNG", raw.toSlice())
        requireSameRawPixels(decoded, main)
        let full = expect Raw.loadPreview(fileName)
        requireSameRawPixels(full.image, main)
        Swag.require(full.orientation == 6 and full.encodedBytes == large.count)
        let thumbnail = expect Raw.loadPreview(fileName, preferredSide: 1)
        requireSameRawPixels(thumbnail.image, thumb)
        Swag.require(thumbnail.orientation == 8 and thumbnail.encodedBytes == small.count)
        let fallback = expect Raw.loadPreview(fileName, {decodePixels: false, decodeMetadata: false}, 65536)
        Swag.require(fallback.image.width == main.width and fallback.image.height == main.height)
        Swag.require(not fallback.image.pixels.count and fallback.orientation == 6)
        var outcome: Swag.Error
        discard catch Raw.loadPreview(fileName, {maxInputBytes: raw.count - 1}) as outcome
        Swag.require(outcome.value() is UnsupportedFormatError)
    }
}

#test
{
    const Lossless: [17] u8 = [0xFF, 0xD8, 0xFF, 0xC3, 0, 11, 12, 0, 1, 0, 1, 1, 1, 0x11, 0, 0xFF, 0xD9]
    let large      = expect File.readAllBytes(getTestDataPath("h2v2.jpg"))
    let small      = expect File.readAllBytes(getTestDataPath("pillow-gray-1x1.jpg"))
    let thumb      = expect Image.decode("thumb.jpg", small.toSlice())
    var missingEnd = rawPreviewFixture(large.toSlice(), small.toSlice(), true)
    missingEnd[192 + large.count - 1] = 0
    let fallback = expect Image.decode("camera.dng", missingEnd.toSlice())
    requireSameRawPixels(fallback, thumb)

    let sensor   = rawPreviewFixture(Lossless, small.toSlice(), true)
    let selected = expect Image.decode("camera.dng", sensor.toSlice())
    requireSameRawPixels(selected, thumb)
}

#test
{
    let large   = expect File.readAllBytes(getTestDataPath("h2v2.jpg"))
    let small   = expect File.readAllBytes(getTestDataPath("pillow-gray-1x1.jpg"))
    var invalid = rawPreviewFixture(large.toSlice(), small.toSlice(), true)
    var outcome: Swag.Error
    rawPutNumber(invalid.toSlice(), 46, 4, 8, true)
    discard catch Image.decode("cycle.dng", invalid.toSlice()) as outcome
    Swag.require(outcome.value() is InvalidFormatError)

    rawPutNumber(invalid.toSlice(), 46, 4, 112, true)
    rawPutNumber(invalid.toSlice(), 164, 4, Swag.U32.Max, true)
    discard catch Image.decode("bounds.dng", invalid.toSlice()) as outcome
    Swag.require(outcome.value() is InvalidFormatError)

    rawPutNumber(invalid.toSlice(), 34, 2, 0, true)
    discard catch Image.decode("ordinary-tiff.dng", invalid.toSlice()) as outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

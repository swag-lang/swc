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

func rawPutDirectory(bytes: [..] u8, offset: u64, entries: [..] const ([4] u32), next: u32, littleEndian: bool)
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

func rawPreviewFixture(large, small: [..] const u8, littleEndian: bool)->Array!{u8}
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

func decodeRawFixture(bytes: [..] const u8, options: DecodeOptions = {}, preferredSide: u32 = 0)->Raw.Preview fail
{
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-raw-fixture-%.DNG", Guid128.random()))
    defer discard catch File.delete(fileName)
    try File.writeAllBytes(fileName, bytes)
    return try Raw.loadPreview(fileName, options, preferredSide)
}

#test
{
    for name in ["camera.Cr2", "camera.NeF", "camera.NrW", "camera.ArW", "camera.SrF", "camera.Sr2", "camera.DnG"]
    {
        Swag.require(Raw.matchesFileName(name) and Image.canLoad(name))
    }

    Swag.require(not Raw.matchesFileName("ordinary.tiff"))
    let large    = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let small    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let main     = expect Image.decode("main.jpg", large.toSlice())
    let thumb    = expect Image.decode("thumb.jpg", small.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-raw-%.DnG", Guid128.random()))
    defer discard catch File.delete(fileName)

    for littleEndian in [true, false]
    {
        let raw = rawPreviewFixture(large.toSlice(), small.toSlice(), littleEndian)
        expect File.writeAllBytes(fileName, raw.toSlice())
        let decoded = expect Raw.loadPreview(fileName)
        requireSameRawPixels(decoded.image, main)

        // Sony SR2 stores the same TIFF-declared JPEG ranges with a Sony Make field.
        const SonyMake: [5] u8 = ['S', 'O', 'N', 'Y', 0]
        var sony = rawPreviewFixture(large.toSlice(), small.toSlice(), littleEndian)
        const MakeOffset = 180_u32
        const SonyRoot: [3][4] u32 = [[271, 2, SonyMake.count, MakeOffset], [274, 3, 1, 6], [330, 13, 1, 64]]
        rawPutDirectory(sony.toSlice(), 8, SonyRoot, 112, littleEndian)
        Memory.copy(sony.storage() + MakeOffset, SonyMake.buffer, SonyMake.count)
        expect File.writeAllBytes(fileName, sony.toSlice())
        requireSameRawPixels(expect Raw.loadPreview(fileName).image, main)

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
        discard catch Raw.loadPreview(fileName, {maxInputBytes: raw.count - 1}) into outcome
        Swag.require(outcome.value() is UnsupportedFormatError)
    }
}

#test
{
    const Lossless: [17] u8 = [0xFF, 0xD8, 0xFF, 0xC3, 0, 11, 12, 0, 1, 0, 1, 1, 1, 0x11, 0, 0xFF, 0xD9]
    let large    = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let small    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let thumb    = expect Image.decode("thumb.jpg", small.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-dng-fallback-%.DNG", Guid128.random()))
    defer discard catch File.delete(fileName)
    var missingEnd = rawPreviewFixture(large.toSlice(), small.toSlice(), true)
    missingEnd[192 + large.count - 1] = 0
    expect File.writeAllBytes(fileName, missingEnd.toSlice())
    let fallback = expect Raw.loadPreview(fileName)
    requireSameRawPixels(fallback.image, thumb)

    let sensor = rawPreviewFixture(Lossless, small.toSlice(), true)
    expect File.writeAllBytes(fileName, sensor.toSlice())
    let selected = expect Raw.loadPreview(fileName)
    requireSameRawPixels(selected.image, thumb)
}

#test
{
    let large    = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let small    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    var invalid  = rawPreviewFixture(large.toSlice(), small.toSlice(), true)
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-dng-invalid-%.DNG", Guid128.random()))
    defer discard catch File.delete(fileName)
    var outcome: Swag.Error
    rawPutNumber(invalid.toSlice(), 46, 4, 8, true)
    expect File.writeAllBytes(fileName, invalid.toSlice())
    discard catch Raw.loadPreview(fileName) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    rawPutNumber(invalid.toSlice(), 46, 4, 112, true)
    rawPutNumber(invalid.toSlice(), 164, 4, Swag.U32.Max, true)
    expect File.writeAllBytes(fileName, invalid.toSlice())
    discard catch Raw.loadPreview(fileName) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    rawPutNumber(invalid.toSlice(), 34, 2, 0, true)
    expect File.writeAllBytes(fileName, invalid.toSlice())
    discard catch Raw.loadPreview(fileName) into outcome
    Swag.require(outcome.value() is UnsupportedFormatError)
}

const NikonScanSoftwareOffset = 136_u32

func rawNikonNoteFixture(jpeg: [..] const u8, innerLittleEndian: bool, scan = false, p7100 = false)->Array!{u8}
{
    const NoteOffset          = 160_u32
    const TiffOffset          = NoteOffset + 10
    const PreviewIfdOffset    = 32_u32
    const JpegOffset          = 72_u32
    const NoteHeader: [10] u8 = ['N', 'i', 'k', 'o', 'n', 0, 2, 0, 0, 0]
    const NikonMake:  [6] u8  = ['N', 'I', 'K', 'O', 'N', 0]
    let size = cast(u32, jpeg.count)
    var result: #returntype
    result.resize(TiffOffset + JpegOffset)
    var header = result.toSlice()
    header[0] = 0x4D
    header[1] = header[0]
    rawPutNumber(header, 2, 2, 42, false)
    rawPutNumber(header, 4, 4, 8, false)
    if scan or p7100
    {
        let identity = cast([..] const u8, p7100 ? "COOLPIX P7100\0" : "Nikon Scan 4.0.3 W\0")
        let tag      = p7100 ? 272_u32 : 305_u32
        let root: [4] [4] u32 = [[271, 2, 6, 128], [274, 3, 1, 6], [tag, 2, cast(u32, identity.count), NikonScanSoftwareOffset], [34665, 4, 1, 64]]
        rawPutDirectory(header, 8, root, 0, false)
        Memory.copy(header.buffer + NikonScanSoftwareOffset, identity.buffer, identity.count)
    }
    else
    {
        let root: [3] [4] u32 = [[271, 2, 6, 128], [274, 3, 1, 6], [34665, 4, 1, 64]]
        rawPutDirectory(header, 8, root, 0, false)
    }

    let exif: [1] [4] u32 = [[37500, 7, 10 + (scan or p7100 ? PreviewIfdOffset : JpegOffset + size), NoteOffset]]
    rawPutDirectory(header, 64, exif, 0, false)
    Memory.copy(header.buffer + 128, NikonMake.buffer, NikonMake.count)
    Memory.copy(header.buffer + NoteOffset, NoteHeader.buffer, NoteHeader.count)
    var note = header[TiffOffset until header.count]
    note[0] = innerLittleEndian ? 0x49_u8 : 0x4D_u8
    note[1] = note[0]
    rawPutNumber(note, 2, 2, 42, innerLittleEndian)
    rawPutNumber(note, 4, 4, 8, innerLittleEndian)
    let privateDirectory: [1] [4] u32 = [[17, 4, 1, PreviewIfdOffset]]
    let previewDirectory: [2] [4] u32 = [[513, 4, 1, JpegOffset], [514, 4, 1, size]]
    rawPutDirectory(note, 8, privateDirectory, 0, innerLittleEndian)
    rawPutDirectory(note, PreviewIfdOffset, previewDirectory, 0, innerLittleEndian)
    result.add(jpeg)
    return #move result
}

func rawRicohNoteFixture(large, small: [..] const u8, innerLittleEndian: bool)->Array!{u8}
{
    const NoteOffset         = 96_u32
    const JpegOffset         = 40_u32
    const NoteHeader: [6] u8 = ['R', 'I', 'C', 'O', 'H', 0]
    let size = cast(u32, small.count)
    var result: #returntype
    result.resize(NoteOffset + JpegOffset)
    var header = result.toSlice()
    header[0] = 0x49
    header[1] = header[0]
    rawPutNumber(header, 2, 2, 42, true)
    rawPutNumber(header, 4, 4, 8, true)
    let root: [5] [4] u32 = [[274, 3, 1, 8],
                             [513, 4, 1, NoteOffset + JpegOffset + size],
                             [514, 4, 1, cast(u32, large.count)],
                             [50706, 1, 4, 1],
                             [50740, 1, JpegOffset + size, NoteOffset]]
    rawPutDirectory(header, 8, root, 0, true)
    var note = header[NoteOffset until header.count]
    Memory.copy(note.buffer, NoteHeader.buffer, NoteHeader.count)
    note[6] = innerLittleEndian ? 0x49_u8 : 0x4D_u8
    note[7] = note[6]
    let previewDirectory: [2] [4] u32 = [[3, 4, 1, size], [4, 4, 1, JpegOffset]]
    rawPutDirectory(note, 8, previewDirectory, 0, innerLittleEndian)
    result.add(small)
    result.add(large)
    return #move result
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let expected = expect Image.decode("preview.jpg", jpeg.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-nikon-%.NEF", Guid128.random()))
    defer discard catch File.delete(fileName)
    for innerLittleEndian in [true, false]
    {
        var raw = rawNikonNoteFixture(jpeg.toSlice(), innerLittleEndian)
        expect File.writeAllBytes(fileName, raw.toSlice())
        let preview = expect Raw.loadPreview(fileName)
        requireSameRawPixels(preview.image, expected)
        Swag.require(preview.orientation == 6 and preview.encodedBytes == jpeg.count)

        requireSameRawPixels(expect decodeRawFixture(raw.toSlice()).image, expected)

        // The JPEG still lives in the outer file but its last byte falls outside the maker note.
        rawPutNumber(raw.toSlice(), 70, 4, cast(u32, raw.count - 161), false)
        var outcome: Swag.Error
        discard catch decodeRawFixture(raw.toSlice()) into outcome
        Swag.require(outcome.value() is InvalidFormatError)
    }
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let expected = expect Image.decode("preview.jpg", jpeg.toSlice())
    for innerLittleEndian in [true, false]
    {
        var raw = rawNikonNoteFixture(jpeg.toSlice(), innerLittleEndian, scan: true)
        requireSameRawPixels(expect decodeRawFixture(raw.toSlice()).image, expected)

        // Ordinary Nikon MakerNotes must still contain their own preview range.
        raw[NikonScanSoftwareOffset] = 'X'
        var ordinary: Swag.Error
        discard catch decodeRawFixture(raw.toSlice()) into ordinary
        Swag.require(ordinary.value() is InvalidFormatError)

        raw[NikonScanSoftwareOffset] = 'N'
        raw.resize(raw.count - 1)
        var truncated: Swag.Error
        discard catch decodeRawFixture(raw.toSlice()) into truncated
        Swag.require(truncated.value() is InvalidFormatError)
    }
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let expected = expect Image.decode("preview.jpg", jpeg.toSlice())
    var padded: Array!{u8}
    padded.add(jpeg.toSlice())
    padded.resize(jpeg.count + 128 * 1024)
    Memory.set(padded.toSlice().buffer + jpeg.count, 0xFF, padded.count - jpeg.count)
    let raw      = rawNikonNoteFixture(padded.toSlice(), true)
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-nikon-%.NrW", Guid128.random()))
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, raw.toSlice())
    let preview = expect Raw.loadPreview(fileName)
    requireSameRawPixels(preview.image, expected)
    Swag.require(preview.orientation == 6 and preview.encodedBytes == jpeg.count)

    // Non-fill trailing bytes still fail end-marker validation.
    padded.toSlice()[padded.count - 1] = 0x7F
    let malformed = rawNikonNoteFixture(padded.toSlice(), true)
    var outcome: Swag.Error
    discard catch decodeRawFixture(malformed.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("restart-progressive.jpg"))
    let expected = expect Image.decode("preview.jpg", jpeg.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-p7100-%.nrw", Guid128.random()))
    defer discard catch File.delete(fileName)

    // The maker note ends before its PreviewIFD, and the declared JPEG range includes a trailer.
    // The APP payload and trailer both contain bytes that resemble an EOI marker.
    const App: [6] u8 = [0xFF, 0xEF, 0, 4, 0xFF, 0xD9]
    var jpegWithApp: Array!{u8}
    jpegWithApp.add(jpeg.toSlice()[0 until 2])
    jpegWithApp.add(App)
    jpegWithApp.add(jpeg.toSlice()[2 to])
    var extended = jpegWithApp
    extended.resize(extended.count + 65)
    const Trailer: [3] u8 = [1, 0xFF, 0xD9]
    extended.add(Trailer)

    for encoded in [jpegWithApp.toSlice(), extended.toSlice()[0 until extended.count - Trailer.count], extended.toSlice()]
    {
        let raw = rawNikonNoteFixture(encoded, true, p7100: true)
        expect File.writeAllBytes(fileName, raw.toSlice())
        let preview = expect Raw.loadPreview(fileName)
        requireSameRawPixels(preview.image, expected)
        Swag.require(preview.orientation == 6 and preview.encodedBytes == jpegWithApp.count)
    }

    // A JPEG with a truncated scan is invalid even when the caller only requests dimensions.
    jpegWithApp.resize(jpegWithApp.count - 2)
    jpegWithApp.add(App)
    let invalid = rawNikonNoteFixture(jpegWithApp.toSlice(), false, p7100: true)
    var outcome: Swag.Error
    discard catch decodeRawFixture(invalid.toSlice(), {decodePixels: false}) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

#test
{
    let large    = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let small    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let main     = expect Image.decode("main.jpg", large.toSlice())
    let thumb    = expect Image.decode("thumb.jpg", small.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-ricoh-%.DNG", Guid128.random()))
    defer discard catch File.delete(fileName)
    for innerLittleEndian in [true, false]
    {
        var raw = rawRicohNoteFixture(large.toSlice(), small.toSlice(), innerLittleEndian)
        expect File.writeAllBytes(fileName, raw.toSlice())
        let full = expect Raw.loadPreview(fileName)
        requireSameRawPixels(full.image, main)
        let preview = expect Raw.loadPreview(fileName, preferredSide: 1)
        requireSameRawPixels(preview.image, thumb)
        Swag.require(preview.orientation == 8 and preview.encodedBytes == small.count)

        // A private offset cannot escape its note to reuse the standard JPEG.
        rawPutNumber(raw.toSlice(), 126, 4, 40 + cast(u32, small.count), innerLittleEndian)
        expect File.writeAllBytes(fileName, raw.toSlice())
        let fallback = expect Raw.loadPreview(fileName, preferredSide: 1)
        requireSameRawPixels(fallback.image, main)
    }
}

// Nikon can store its reduced bitmap in IFD0 alongside a larger JPEG preview.
#test
{
    const Make:    [6] u8  = ['N', 'I', 'K', 'O', 'N', 0]
    const RgbRows: [12] u8 = [255, 0, 0, 0, 255, 0, 0, 0, 255, 255, 255, 0]
    const SubOffset        = 176_u32
    const BitsOffset       = 224_u32
    const MakeOffset       = 230_u32
    const RgbOffset        = 236_u32
    const JpegOffset       = RgbOffset + RgbRows.count
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let expected = expect Image.decode("preview.jpg", jpeg.toSlice())
    let name     = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-nikon-rgb-%.NEF", Guid128.random()))
    defer discard catch File.delete(name)

    for littleEndian in [true, false]
    {
        var raw: Array!{u8}
        raw.resize(JpegOffset)
        let header = raw.toSlice()
        header[0] = littleEndian ? 0x49_u8 : 0x4D_u8
        header[1] = header[0]
        rawPutNumber(header, 2, 2, 42, littleEndian)
        rawPutNumber(header, 4, 4, 8, littleEndian)
        const Fields: [13][4] u32 = [[254, 4, 1, 1], [256, 4, 1, 2], [257, 4, 1, 2], [258, 3, 3, BitsOffset],
                                     [259, 3, 1, 1], [262, 3, 1, 2], [271, 2, Make.count, MakeOffset], [273, 4, 1, RgbOffset],
                                     [274, 3, 1, 6], [277, 3, 1, 3], [278, 4, 1, 2], [279, 4, 1, RgbRows.count], [330, 4, 1, SubOffset]]
        let sub: [2][4] u32 = [[513, 4, 1, JpegOffset], [514, 4, 1, cast(u32, jpeg.count)]]
        rawPutDirectory(header, 8, Fields, 0, littleEndian)
        rawPutDirectory(header, SubOffset, sub, 0, littleEndian)
        for channel in 3
        {
            rawPutNumber(header, BitsOffset + channel * 2, 2, 8, littleEndian)
        }

        Memory.copy(raw.storage() + MakeOffset, Make.buffer, Make.count)
        Memory.copy(raw.storage() + RgbOffset, RgbRows.buffer, RgbRows.count)
        raw.add(jpeg.toSlice())
        expect File.writeAllBytes(name, raw.toSlice())

        let full = expect Raw.loadPreview(name)
        Swag.require(full.format == .JPEG and full.orientation == 6 and full.encodedBytes == jpeg.count)
        requireSameRawPixels(full.image, expected)
        let thumb = expect Raw.loadPreview(name, preferredSide: 2)
        Swag.require(thumb.format == .TiffRgb and thumb.orientation == 6 and thumb.encodedBytes == RgbRows.count)
        Swag.require(thumb.image.width == 2 and thumb.image.height == 2 and thumb.image.pixelFormat == .RGB8)
        Swag.require(Memory.compare(thumb.image.pixels.storage(), RgbRows.buffer + 6, 6) == 0)
        Swag.require(Memory.compare(thumb.image.pixels.storage() + 6, RgbRows.buffer, 6) == 0)

        // The bitmap remains usable if the JPEG's declared range contains damaged pixels.
        raw[raw.count - 1] = 0
        let fallback = expect decodeRawFixture(raw.toSlice())
        requireSameRawPixels(fallback.image, thumb.image)
    }
}

#test
{
    const Make: [6] u8 = ['N', 'I', 'K', 'O', 'N', 0]
    const Child        = 64_u64
    const Data         = 160_u64
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let expected = expect Image.decode("preview.jpg", jpeg.toSlice())
    for littleEndian in [true, false]
    {
        var raw: Array!{u8}
        raw.resize(Data)
        let tiff = raw.toSlice()
        tiff[0] = littleEndian ? 0x49_u8 : 0x4D_u8
        tiff[1] = tiff[0]
        rawPutNumber(tiff, 2, 2, 42, littleEndian)
        rawPutNumber(tiff, 4, 4, 8, littleEndian)
        const Root: [2][4] u32 = [[271, 2, 6, 40], [330, 4, 1, 64]]
        let preview: [4][4] u32 = [[259, 3, 1, 6], [513, 4, 1, 160], [514, 4, 1, cast(u32, jpeg.count)], [531, 3, 1, 1]]
        rawPutDirectory(tiff, 8, Root, 0, littleEndian)
        Memory.copy(raw.storage() + 40, Make.buffer, Make.count)
        rawPutDirectory(tiff, Child, preview, 0, littleEndian)
        rawPutNumber(tiff, Child, 2, 3, littleEndian)
        raw.add(jpeg.toSlice())
        requireSameRawPixels(expect decodeRawFixture(raw.toSlice()).image, expected)

        rawPutNumber(raw.toSlice(), Child + 2 + 3 * 12 + 8, 2, 3, littleEndian)
        var error: Swag.Error
        discard catch decodeRawFixture(raw.toSlice()) into error
        Swag.require(error.value() is InvalidFormatError)
    }
}

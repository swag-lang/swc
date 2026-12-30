#global #[Swag.StrictSafety]

#global private

using Swag, Core, Core.Errors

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
    putTiffNumber(header, 2, 2, 42, littleEndian)
    putTiffNumber(header, 4, 4, 8, littleEndian)
    let version = littleEndian ? 1_u32 : 0x01000000_u32
    let root: [3] [4] u32 = [[274, 3, 1, 6], [330, 13, 1, 64], [50706, 1, 4, version]]
    let sub:  [3] [4] u32 = [[259, 3, 1, 7], [273, 4, 2, 164], [279, 4, 2, 172]]
    let next: [3] [4] u32 = [[274, 3, 1, 8], [513, 4, 1, smallOffset], [514, 4, 1, smallLength]]
    putTiffDirectory(header, 8, root, 112, littleEndian)
    putTiffDirectory(header, 64, sub, 0, littleEndian)
    putTiffDirectory(header, 112, next, 0, littleEndian)
    putTiffNumber(header, 164, 4, LargeOffset, littleEndian)
    putTiffNumber(header, 168, 4, LargeOffset + firstStrip, littleEndian)
    putTiffNumber(header, 172, 4, firstStrip, littleEndian)
    putTiffNumber(header, 176, 4, largeLength - firstStrip, littleEndian)
    result.add(large)
    result.add(small)
    return #move result
}

func requireSameRawPixels(preview, reference: Image)
{
    Swag.require(preview.width == reference.width and preview.height == reference.height)
    Swag.require(preview.pixelFormat == reference.pixelFormat and preview.pixels.count == reference.pixels.count)
    Swag.require(Slice.equals(preview.pixels.toSlice(), reference.pixels.toSlice()))
}

func decodeRawFixture(bytes: [..] const u8, options: DecodeOptions = {}, preferredSide: u32 = 0)->Raw.Preview fail
{
    let fileName = makeTempImagePath(".DNG", prefix: "swag-raw-fixture-")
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
    let fileName = makeTempImagePath(".DnG", prefix: "swag-raw-")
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
        putTiffDirectory(sony.toSlice(), 8, SonyRoot, 112, littleEndian)
        Slice.copy(sony.toSlice()[MakeOffset until MakeOffset + SonyMake.count], SonyMake)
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
        requireError(try Raw.loadPreview(fileName, {maxInputBytes: raw.count - 1}), UnsupportedFormatError)
    }
}

#test
{
    const Lossless: [17] u8 = [0xFF, 0xD8, 0xFF, 0xC3, 0, 11, 12, 0, 1, 0, 1, 1, 1, 0x11, 0, 0xFF, 0xD9]
    let large    = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let small    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let thumb    = expect Image.decode("thumb.jpg", small.toSlice())
    let fileName = makeTempImagePath(".DNG", prefix: "swag-dng-fallback-")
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
    let fileName = makeTempImagePath(".DNG", prefix: "swag-dng-invalid-")
    defer discard catch File.delete(fileName)
    putTiffNumber(invalid.toSlice(), 46, 4, 8, true)
    expect File.writeAllBytes(fileName, invalid.toSlice())
    requireError(try Raw.loadPreview(fileName), InvalidFormatError)

    putTiffNumber(invalid.toSlice(), 46, 4, 112, true)
    putTiffNumber(invalid.toSlice(), 164, 4, Swag.U32.Max, true)
    expect File.writeAllBytes(fileName, invalid.toSlice())
    requireError(try Raw.loadPreview(fileName), InvalidFormatError)

    putTiffNumber(invalid.toSlice(), 34, 2, 0, true)
    expect File.writeAllBytes(fileName, invalid.toSlice())
    requireError(try Raw.loadPreview(fileName), UnsupportedFormatError)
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
    putTiffNumber(header, 2, 2, 42, false)
    putTiffNumber(header, 4, 4, 8, false)
    if scan or p7100
    {
        let identity = cast([..] const u8, p7100 ? "COOLPIX P7100\0" : "Nikon Scan 4.0.3 W\0")
        let tag      = p7100 ? 272_u32 : 305_u32
        let root: [4] [4] u32 = [[271, 2, 6, 128], [274, 3, 1, 6], [tag, 2, cast(u32, identity.count), NikonScanSoftwareOffset], [34665, 4, 1, 64]]
        putTiffDirectory(header, 8, root, 0, false)
        Slice.copy(header[NikonScanSoftwareOffset until NikonScanSoftwareOffset + identity.count], identity)
    }
    else
    {
        let root: [3] [4] u32 = [[271, 2, 6, 128], [274, 3, 1, 6], [34665, 4, 1, 64]]
        putTiffDirectory(header, 8, root, 0, false)
    }

    let exif: [1] [4] u32 = [[37500, 7, 10 + (scan or p7100 ? PreviewIfdOffset : JpegOffset + size), NoteOffset]]
    putTiffDirectory(header, 64, exif, 0, false)
    Slice.copy(header[128 until 128 + NikonMake.count], NikonMake)
    Slice.copy(header[NoteOffset until NoteOffset + NoteHeader.count], NoteHeader)
    var note = header[TiffOffset until header.count]
    note[0] = innerLittleEndian ? 0x49_u8 : 0x4D_u8
    note[1] = note[0]
    putTiffNumber(note, 2, 2, 42, innerLittleEndian)
    putTiffNumber(note, 4, 4, 8, innerLittleEndian)
    let privateDirectory: [1] [4] u32 = [[17, 4, 1, PreviewIfdOffset]]
    let previewDirectory: [2] [4] u32 = [[513, 4, 1, JpegOffset], [514, 4, 1, size]]
    putTiffDirectory(note, 8, privateDirectory, 0, innerLittleEndian)
    putTiffDirectory(note, PreviewIfdOffset, previewDirectory, 0, innerLittleEndian)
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
    putTiffNumber(header, 2, 2, 42, true)
    putTiffNumber(header, 4, 4, 8, true)
    let root: [5] [4] u32 = [[274, 3, 1, 8],
                             [513, 4, 1, NoteOffset + JpegOffset + size],
                             [514, 4, 1, cast(u32, large.count)],
                             [50706, 1, 4, 1],
                             [50740, 1, JpegOffset + size, NoteOffset]]
    putTiffDirectory(header, 8, root, 0, true)
    var note = header[NoteOffset until header.count]
    Slice.copy(note[until NoteHeader.count], NoteHeader)
    note[6] = innerLittleEndian ? 0x49_u8 : 0x4D_u8
    note[7] = note[6]
    let previewDirectory: [2] [4] u32 = [[3, 4, 1, size], [4, 4, 1, JpegOffset]]
    putTiffDirectory(note, 8, previewDirectory, 0, innerLittleEndian)
    result.add(small)
    result.add(large)
    return #move result
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let expected = expect Image.decode("preview.jpg", jpeg.toSlice())
    let fileName = makeTempImagePath(".NEF", prefix: "swag-nikon-")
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
        putTiffNumber(raw.toSlice(), 70, 4, cast(u32, raw.count - 161), false)
        requireError(try decodeRawFixture(raw.toSlice()), InvalidFormatError)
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
        requireError(try decodeRawFixture(raw.toSlice()), InvalidFormatError)

        raw[NikonScanSoftwareOffset] = 'N'
        raw.resize(raw.count - 1)
        requireError(try decodeRawFixture(raw.toSlice()), InvalidFormatError)
    }
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let expected = expect Image.decode("preview.jpg", jpeg.toSlice())
    var padded: Array!{u8}
    padded.add(jpeg.toSlice())
    padded.resize(jpeg.count + 128 * 1024)
    Slice.fill(padded.toSlice()[jpeg.count to], 0xFF_u8)
    let raw      = rawNikonNoteFixture(padded.toSlice(), true)
    let fileName = makeTempImagePath(".NrW", prefix: "swag-nikon-")
    defer discard catch File.delete(fileName)
    expect File.writeAllBytes(fileName, raw.toSlice())
    let preview = expect Raw.loadPreview(fileName)
    requireSameRawPixels(preview.image, expected)
    Swag.require(preview.orientation == 6 and preview.encodedBytes == jpeg.count)

    // Non-fill trailing bytes still fail end-marker validation.
    padded.toSlice()[padded.count - 1] = 0x7F
    let malformed = rawNikonNoteFixture(padded.toSlice(), true)
    requireError(try decodeRawFixture(malformed.toSlice()), InvalidFormatError)
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("restart-progressive.jpg"))
    let expected = expect Image.decode("preview.jpg", jpeg.toSlice())
    let fileName = makeTempImagePath(".nrw", prefix: "swag-p7100-")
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

    for variant in 3
    {
        let trailerBytes = variant == 1 ? cast(u64, Trailer.count) : 0_u64
        let encoded = variant == 0 ? jpegWithApp.toSlice() : extended.toSlice()[until extended.count - trailerBytes]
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
    requireError(try decodeRawFixture(invalid.toSlice(), {decodePixels: false}), InvalidFormatError)
}

#test
{
    let large    = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let small    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let main     = expect Image.decode("main.jpg", large.toSlice())
    let thumb    = expect Image.decode("thumb.jpg", small.toSlice())
    let fileName = makeTempImagePath(".DNG", prefix: "swag-ricoh-")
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
        putTiffNumber(raw.toSlice(), 126, 4, 40 + cast(u32, small.count), innerLittleEndian)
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
    let name     = makeTempImagePath(".NEF", prefix: "swag-nikon-rgb-")
    defer discard catch File.delete(name)

    for littleEndian in [true, false]
    {
        var raw: Array!{u8}
        raw.resize(JpegOffset)
        let header = raw.toSlice()
        header[0] = littleEndian ? 0x49_u8 : 0x4D_u8
        header[1] = header[0]
        putTiffNumber(header, 2, 2, 42, littleEndian)
        putTiffNumber(header, 4, 4, 8, littleEndian)
        const Fields: [13][4] u32 = [[254, 4, 1, 1], [256, 4, 1, 2], [257, 4, 1, 2], [258, 3, 3, BitsOffset],
                                     [259, 3, 1, 1], [262, 3, 1, 2], [271, 2, Make.count, MakeOffset], [273, 4, 1, RgbOffset],
                                     [274, 3, 1, 6], [277, 3, 1, 3], [278, 4, 1, 2], [279, 4, 1, RgbRows.count], [330, 4, 1, SubOffset]]
        let sub: [2][4] u32 = [[513, 4, 1, JpegOffset], [514, 4, 1, cast(u32, jpeg.count)]]
        putTiffDirectory(header, 8, Fields, 0, littleEndian)
        putTiffDirectory(header, SubOffset, sub, 0, littleEndian)
        for channel in 3
        {
            putTiffNumber(header, BitsOffset + channel * 2, 2, 8, littleEndian)
        }

        Slice.copy(raw.toSlice()[MakeOffset until MakeOffset + Make.count], Make)
        Slice.copy(raw.toSlice()[RgbOffset until RgbOffset + RgbRows.count], RgbRows)
        raw.add(jpeg.toSlice())
        expect File.writeAllBytes(name, raw.toSlice())

        let full = expect Raw.loadPreview(name)
        Swag.require(full.format == .JPEG and full.orientation == 6 and full.encodedBytes == jpeg.count)
        requireSameRawPixels(full.image, expected)
        let thumb = expect Raw.loadPreview(name, preferredSide: 2)
        Swag.require(thumb.format == .TiffRgb and thumb.orientation == 6 and thumb.encodedBytes == RgbRows.count)
        Swag.require(thumb.image.width == 2 and thumb.image.height == 2 and thumb.image.pixelFormat == .RGB8)
        Swag.require(Slice.equals(thumb.image.pixels.toSlice()[until 6], RgbRows[6 until 12]))
        Swag.require(Slice.equals(thumb.image.pixels.toSlice()[6 until 12], RgbRows[until 6]))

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
        putTiffNumber(tiff, 2, 2, 42, littleEndian)
        putTiffNumber(tiff, 4, 4, 8, littleEndian)
        const Root: [2][4] u32 = [[271, 2, 6, 40], [330, 4, 1, 64]]
        let preview: [4][4] u32 = [[259, 3, 1, 6], [513, 4, 1, 160], [514, 4, 1, cast(u32, jpeg.count)], [531, 3, 1, 1]]
        putTiffDirectory(tiff, 8, Root, 0, littleEndian)
        Slice.copy(raw.toSlice()[40 until 40 + Make.count], Make)
        putTiffDirectory(tiff, Child, preview, 0, littleEndian)
        putTiffNumber(tiff, Child, 2, 3, littleEndian)
        raw.add(jpeg.toSlice())
        requireSameRawPixels(expect decodeRawFixture(raw.toSlice()).image, expected)

        putTiffNumber(raw.toSlice(), Child + 2 + 3 * 12 + 8, 2, 3, littleEndian)
        requireError(try decodeRawFixture(raw.toSlice()), InvalidFormatError)
    }
}

#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func writeOrfEntry(writer: *ByteStream, tag, kind: u16, count, value: u32, littleEndian: bool)
{
    if littleEndian
    {
        writer.writeLittleEndian(tag)
        writer.writeLittleEndian(kind)
        writer.writeLittleEndian(count)
        writer.writeLittleEndian(value)
    }
    else
    {
        writer.writeBigEndian(tag)
        writer.writeBigEndian(kind)
        writer.writeBigEndian(count)
        writer.writeBigEndian(value)
    }
}

enum OrfFixtureNote
{
    Legacy
    Olympus
    OmSystem
}

func makeOrfFixture(large, thumb: [..] const u8, variant: OrfFixtureNote, truncatedPreview = false)->Array!{u8}
{
    const ExifOffset = 38_u32
    const NoteOffset = 56_u32
    const LegacySlot = 11 * 1024
    let thumbBytes       = cast(u32, thumb.count)
    let largeBytes       = cast(u32, large.count)
    let legacy           = variant == .Legacy
    let noteLittleEndian = variant != .OmSystem

    var note: Array!{u8}
    var writer = ByteStream.openWrite(ref note)
    if legacy
    {
        const Header: [8] u8 = ['O', 'L', 'Y', 'M', 'P', 0, 1, 0]
        writer.writeBytes(Header)
        writer.writeLittleEndian(1_u16)
        writeOrfEntry(ref writer, 0x0100, 7, LegacySlot, NoteOffset + 26, true)
        writer.writeLittleEndian(0_u32)
    }
    else
    {
        const OlympusHeader:  [12] u8 = ['O', 'L', 'Y', 'M', 'P', 'U', 'S', 0, 'I', 'I', 3, 0]
        const OmSystemHeader: [16] u8 = ['O', 'M', ' ', 'S', 'Y', 'S', 'T', 'E', 'M', 0, 0, 0, 'M', 'M', 0, 4]
        let header: [..] const u8 = noteLittleEndian ? OlympusHeader : OmSystemHeader
        let settingsOffset        = cast(u32, header.count) + 30
        let thumbOffset           = settingsOffset + 30
        let largeOffset           = thumbOffset + thumbBytes
        writer.writeBytes(header)
        if noteLittleEndian
        {
            writer.writeLittleEndian(2_u16)
        }
        else
        {
            writer.writeBigEndian(2_u16)
        }

        writeOrfEntry(ref writer, 0x0100, 7, thumbBytes, thumbOffset, noteLittleEndian)
        writeOrfEntry(ref writer, 0x2020, 13, 1, settingsOffset, noteLittleEndian)
        writer.writeLittleEndian(0_u32)
        if noteLittleEndian
        {
            writer.writeLittleEndian(2_u16)
        }
        else
        {
            writer.writeBigEndian(2_u16)
        }

        let previewBytes = truncatedPreview ? largeBytes + 1 : largeBytes
        writeOrfEntry(ref writer, 0x0101, 4, 1, largeOffset, noteLittleEndian)
        writeOrfEntry(ref writer, 0x0102, 4, 1, previewBytes, noteLittleEndian)
        writer.writeLittleEndian(0_u32)
        writer.writeBytes(thumb)
        writer.writeBytes(large)
    }

    var result: #returntype
    writer = ByteStream.openWrite(ref result)
    writer.writeLittleEndian(0x4949_u16)
    writer.writeLittleEndian(legacy ? 0x5352_u16 : 0x4F52_u16)
    writer.writeLittleEndian(8_u32)
    writer.writeLittleEndian(2_u16)
    writeOrfEntry(ref writer, 0x0112, 3, 1, 8, true)
    writeOrfEntry(ref writer, 0x8769, 4, 1, ExifOffset, true)
    writer.writeLittleEndian(0_u32)
    writer.writeLittleEndian(1_u16)
    writeOrfEntry(ref writer, 0x927C, 7, cast(u32, note.count), NoteOffset, true)
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(note.toSlice())
    if legacy
    {
        writer.writeBytes(thumb)
        for LegacySlot - thumbBytes
        {
            writer.writeLittleEndian(0xFF_u8)
        }
    }

    return #move result
}

#test
{
    let large = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let thumb = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let path  = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-orf-%.ORF", Guid128.random()))
    defer discard catch File.delete(path)
    Swag.require(Raw.matchesFileName(path) and Image.canLoad(path))

    for variant in [OrfFixtureNote.Legacy, .Olympus, .OmSystem]
    {
        let file = makeOrfFixture(large.toSlice(), thumb.toSlice(), variant)
        expect File.writeAllBytes(path, file.toSlice())
        let largest = expect Raw.loadPreview(path)
        Swag.require(largest.orientation == 8)
        let legacy = variant == .Legacy
        Swag.require(largest.encodedBytes == (legacy ? thumb.count : large.count))
        Swag.require(largest.image.width == (legacy ? 1 : 660))
        let smallest = expect Raw.loadPreview(path, preferredSide: 1)
        Swag.require(smallest.orientation == 8 and smallest.encodedBytes == thumb.count)
        Swag.require(smallest.image.width == 1 and smallest.image.height == 1)
    }
}

#test
{
    let large = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let thumb = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let file  = makeOrfFixture(large.toSlice(), thumb.toSlice(), .Olympus, truncatedPreview: true)
    let image = expect Image.decode("camera.orf", file.toSlice())
    Swag.require(image.width == 1 and image.height == 1)

    let malformed = makeOrfFixture(large.toSlice(), thumb.toSlice()[0 until 0], .Olympus, truncatedPreview: true)
    var outcome: Swag.Error
    discard catch Image.decode("malformed.orf", malformed.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

#test
{
    let path = getTestFixturePath("filesamples-sample.orf")
    Swag.require(Raw.matchesFileName(path) and Image.canLoad(path))

    let image = expect Image.load(path)
    Swag.require(image.width == 160 and image.height == 120 and image.pixelFormat == .BGR8)

    // The sample's 160 × 120 embedded JPEG was decoded independently with ImageMagick.
    let rgb       = image.convertedTo(.RGB8)
    let reference = expect File.readAllBytes(getTestFixturePath("filesamples-sample.orf.rgb"))
    Swag.require(reference.count == rgb.byteCount)
    var maximumError = 0_s32
    var totalError   = 0_u32
    for index in rgb.byteCount
    {
        let error = Math.abs(cast(s32, rgb.pixels[index]) - cast(s32, reference[index]))
        maximumError = Math.max(maximumError, error)
        totalError   += cast(u32, error)
    }

    Swag.require(maximumError <= 32)
    Swag.require(totalError <= cast(u32, rgb.byteCount) * 2)
}

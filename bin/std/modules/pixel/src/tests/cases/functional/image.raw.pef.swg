#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func writePefField(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeBigEndian(tag)
    writer.writeBigEndian(kind)
    writer.writeBigEndian(count)
    writer.writeBigEndian(value)
}

func pefFixture(large, medium, small: [..] const u8, shortenNote = false)->Array!{u8}
{
    const RootOffset         = 8_u32
    const ExifOffset         = RootOffset + 2 + 3 * 12 + 4
    const MakeOffset         = ExifOffset + 2 + 12 + 4
    const NoteOffset         = MakeOffset + 8
    const NoteHeader: [6] u8 = ['A', 'O', 'C', 0, 'I', 'I']
    const MediumOffset       = NoteOffset + 6 + 2 + 2 * 12 + 4
    let noteLength = MediumOffset - NoteOffset + cast(u32, medium.count)
    let smallIfd   = NoteOffset + noteLength
    let largeIfd   = smallIfd + 2 + 2 * 12 + 4
    let smallJpeg  = largeIfd + 2 + 2 * 12 + 4
    let largeJpeg  = smallJpeg + cast(u32, small.count)

    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writer.writeBytes(cast([..] const u8, "MM"))
    writer.writeBigEndian(42_u16)
    writer.writeBigEndian(RootOffset)
    writer.writeBigEndian(3_u16)
    writePefField(ref writer, 271, 2, 8, MakeOffset)
    writePefField(ref writer, 274, 3, 1, 6_u32 << 16)
    writePefField(ref writer, 34665, 4, 1, ExifOffset)
    writer.writeBigEndian(smallIfd)

    writer.writeBigEndian(1_u16)
    writePefField(ref writer, 37500, 7, noteLength - (shortenNote ? 1 : 0), NoteOffset)
    writer.writeBigEndian(0_u32)
    writer.writeBytes(cast([..] const u8, "PENTAX\0\0"))

    // The local note is little-endian and addresses its JPEG from the start of the outer TIFF.
    writer.writeBytes(NoteHeader)
    writer.writeLittleEndian(2_u16)
    writer.writeLittleEndian(3_u16)
    writer.writeLittleEndian(4_u16)
    writer.writeLittleEndian(1_u32)
    writer.writeLittleEndian(cast(u32, medium.count))
    writer.writeLittleEndian(4_u16)
    writer.writeLittleEndian(4_u16)
    writer.writeLittleEndian(1_u32)
    writer.writeLittleEndian(MediumOffset)
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(medium)

    writer.writeBigEndian(2_u16)
    writePefField(ref writer, 513, 4, 1, smallJpeg)
    writePefField(ref writer, 514, 4, 1, cast(u32, small.count))
    writer.writeBigEndian(largeIfd)
    writer.writeBigEndian(2_u16)
    writePefField(ref writer, 513, 4, 1, largeJpeg)
    writePefField(ref writer, 514, 4, 1, cast(u32, large.count))
    writer.writeBigEndian(0_u32)
    writer.writeBytes(small)
    writer.writeBytes(large)
    return #move result
}

#test
{
    let large   = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let medium  = expect File.readAllBytes(getTestFixturePath("cmyk-subsampled-11x13.jpg"))
    let small   = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let fixture = pefFixture(large.toSlice(), medium.toSlice(), small.toSlice())
    let name    = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-pentax-%.PeF", Guid128.random()))
    defer discard catch File.delete(name)
    expect File.writeAllBytes(name, fixture.toSlice())

    Swag.require(Raw.matchesFileName(name) and Image.canLoad(name))
    let full = expect Raw.loadPreview(name)
    Swag.require(full.image.width == 1024 and full.image.height == 768)

    let thumbnail = expect Raw.loadPreview(name, preferredSide: 1)
    Swag.require(thumbnail.image.width == 1 and thumbnail.image.height == 1 and thumbnail.orientation == 6)

    let preview   = expect Raw.loadPreview(name, preferredSide: 12)
    let reference = expect Image.decode("reference.jpg", medium.toSlice())
    Swag.require(preview.image.width == reference.width and preview.image.height == reference.height)
    Swag.require(preview.orientation == 6 and preview.encodedBytes == medium.count)
    Swag.require(Memory.compare(preview.image.pixels.storage(), reference.pixels.storage(), reference.pixels.count) == 0)

    // The JPEG still lives in the file but extends beyond the declared maker note.
    let truncated = pefFixture(large.toSlice(), medium.toSlice(), small.toSlice(), shortenNote: true)
    expect File.writeAllBytes(name, truncated.toSlice())
    let fallback = expect Raw.loadPreview(name, preferredSide: 12)
    Swag.require(fallback.image.width == full.image.width and fallback.image.height == full.image.height)
}

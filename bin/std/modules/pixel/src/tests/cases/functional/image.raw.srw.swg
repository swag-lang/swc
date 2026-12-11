#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core

func writeSrwField(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeBigEndian(tag)
    writer.writeBigEndian(kind)
    writer.writeBigEndian(count)
    writer.writeBigEndian(value)
}

func srwFixture(large, medium: [..] const u8, invalidPreview = false)->Array!{u8}
{
    const RootOffset   = 8_u32
    const MakeOffset   = RootOffset + 2 + 4 * 12 + 4
    const ExifOffset   = MakeOffset + 8
    const NoteOffset   = ExifOffset + 2 + 12 + 4
    const NoteSize     = 2 + 2 * 12 + 4
    const PreviewIfd   = NoteOffset + NoteSize
    const MediumOffset = PreviewIfd + 2 + 3 * 12 + 4
    let fullIfd  = MediumOffset + cast(u32, medium.count)
    let fullJpeg = fullIfd + 2 + 2 * 12 + 4
    let pointer  = invalidPreview ? cast(u32, Swag.U32.Max) : cast(u32, NoteSize)

    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writer.writeBytes(cast([..] const u8, "MM"))
    writer.writeBigEndian(42_u16)
    writer.writeBigEndian(RootOffset)
    writer.writeBigEndian(4_u16)
    writeSrwField(ref writer, 271, 2, 8, MakeOffset)
    writeSrwField(ref writer, 274, 3, 1, 6_u32 << 16)
    writeSrwField(ref writer, 330, 4, 1, fullIfd)
    writeSrwField(ref writer, 34665, 4, 1, ExifOffset)
    writer.writeBigEndian(0_u32)

    writer.writeBytes(cast([..] const u8, "SAMSUNG\0"))
    writer.writeBigEndian(1_u16)
    writeSrwField(ref writer, 37500, 7, NoteSize, NoteOffset)
    writer.writeBigEndian(0_u32)

    writer.writeBigEndian(2_u16)
    writeSrwField(ref writer, 1, 7, 4, 0x30313030_u32)     // Type 2 maker note version "0100".
    writeSrwField(ref writer, 53, 4, 1, pointer)
    writer.writeBigEndian(0_u32)

    // The preview directory and JPEG both follow the declared note, using its offset base.
    writer.writeBigEndian(3_u16)
    writeSrwField(ref writer, 274, 3, 1, 8_u32 << 16)
    writeSrwField(ref writer, 513, 4, 1, MediumOffset - NoteOffset)
    writeSrwField(ref writer, 514, 4, 1, cast(u32, medium.count))
    writer.writeBigEndian(0_u32)
    writer.writeBytes(medium)

    writer.writeBigEndian(2_u16)
    writeSrwField(ref writer, 513, 4, 1, fullJpeg)
    var padding: [88] u8
    writeSrwField(ref writer, 514, 4, 1, cast(u32, large.count + padding.count))
    writer.writeBigEndian(0_u32)
    writer.writeBytes(large)
    writer.writeBytes(padding)
    return #move result
}

#test
{
    let large  = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let medium = expect File.readAllBytes(getTestFixturePath("cmyk-subsampled-11x13.jpg"))
    let name   = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-samsung-%.SrW", Guid128.random()))
    defer discard catch File.delete(name)

    Swag.require(Raw.matchesFileName(name) and Image.canLoad(name))
    let fixture = srwFixture(large.toSlice(), medium.toSlice())
    expect File.writeAllBytes(name, fixture.toSlice())

    let full = expect Raw.loadPreview(name)
    Swag.require(full.image.width == 1024 and full.image.height == 768 and full.orientation == 6)

    let preview   = expect Raw.loadPreview(name, preferredSide: 12)
    let reference = expect Image.decode("reference.jpg", medium.toSlice())
    Swag.require(preview.image.width == reference.width and preview.image.height == reference.height)
    Swag.require(preview.orientation == 8 and preview.encodedBytes == medium.count)
    Swag.require(Memory.compare(preview.image.pixels.storage(), reference.pixels.storage(), reference.pixels.count) == 0)

    let malformed = srwFixture(large.toSlice(), medium.toSlice(), invalidPreview: true)
    expect File.writeAllBytes(name, malformed.toSlice())
    let fallback = expect Raw.loadPreview(name, preferredSide: 12)
    Swag.require(fallback.image.width == 1024 and fallback.image.height == 768 and fallback.orientation == 6)
}

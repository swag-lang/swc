#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

func writeMrwEntry(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeBigEndian(tag)
    writer.writeBigEndian(kind)
    writer.writeBigEndian(count)
    writer.writeBigEndian(value)
}

func makeMrwFixture(jpeg, thumb: [..] const u8, repair, badPreview: bool, usePair = false)->Array!{u8}
{
    const ExifOffset = 62_u32
    const NoteOffset = 80_u32
    let noteBytes  = usePair ? 30_u32 : 18_u32
    let jpegOffset = NoteOffset + noteBytes
    let thumbBytes = cast(u32, thumb.count)
    let jpegBytes  = cast(u32, jpeg.count)

    var tiff: Array!{u8}
    var writer = ByteStream.openWrite(ref tiff)
    writer.writeBigEndian(0x4D4D002A_u32)
    writer.writeBigEndian(8_u32)
    writer.writeBigEndian(4_u16)
    writeMrwEntry(ref writer, 0x0112, 3, 1, 6 << 16)
    writeMrwEntry(ref writer, 0x0201, 4, 1, thumbBytes ? jpegOffset + jpegBytes : 0)
    writeMrwEntry(ref writer, 0x0202, 4, 1, thumbBytes)
    writeMrwEntry(ref writer, 0x8769, 4, 1, ExifOffset)
    writer.writeBigEndian(0_u32)

    writer.writeBigEndian(1_u16)
    writeMrwEntry(ref writer, 0x927C, 7, noteBytes, NoteOffset)
    writer.writeBigEndian(0_u32)

    let previewOffset = badPreview ? jpegOffset + jpegBytes + thumbBytes : jpegOffset
    if usePair
    {
        writer.writeBigEndian(2_u16)
        writeMrwEntry(ref writer, 0x0088, 4, 1, previewOffset)
        writeMrwEntry(ref writer, 0x0089, 4, 1, jpegBytes)
    }
    else
    {
        writer.writeBigEndian(1_u16)
        writeMrwEntry(ref writer, 0x0081, 7, jpegBytes, previewOffset)
    }

    writer.writeBigEndian(0_u32)
    writer.writeBytes(jpeg)
    writer.writeBytes(thumb)
    if repair
    {
        tiff[jpegOffset] = 0
    }

    var result: #returntype
    writer = ByteStream.openWrite(ref result)
    writer.writeBigEndian(0x004D524D_u32)
    writer.writeBigEndian(16 + cast(u32, tiff.count))
    writer.writeBigEndian(0x00505244_u32)
    writer.writeBigEndian(0_u32)
    writer.writeBigEndian(0x00545457_u32)
    writer.writeBigEndian(cast(u32, tiff.count))
    writer.writeBytes(tiff.toSlice())
    return #move result
}

#test
{
    let large     = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let small     = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let reference = expect Image.decode("preview.jpg", large.toSlice())
    let path      = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-mrw-%.MrW", Guid128.random()))
    defer discard catch File.delete(path)
    Swag.require(Raw.matchesFileName(path) and Image.canLoad(path))

    for repair in [false, true]
    {
        let file  = makeMrwFixture(large.toSlice(), small.toSlice(), repair, false, usePair: not repair)
        let bytes = file.toSlice()
        Swag.require(Raw.hasMrwSignature(bytes))
        let selected = expect Raw.findMrwPreview(bytes, 0)
        Swag.require(selected.repairJpegStart == repair)
        Swag.require(bytes[selected.data.offset] == (repair ? 0_u8 : 0xFF_u8))

        expect File.writeAllBytes(path, bytes)
        let preview = expect Raw.loadPreview(path)
        Swag.require(preview.orientation == 6 and preview.encodedBytes == large.count)
        Swag.require(preview.image.width == reference.width and preview.image.height == reference.height)
        Swag.require(preview.image.pixelFormat == reference.pixelFormat)
        Swag.require(Memory.compare(preview.image.pixels.storage(), reference.pixels.storage(), reference.pixels.count) == 0)

        let thumbnail = expect Raw.loadPreview(path, preferredSide: 1)
        Swag.require(thumbnail.orientation == 6 and thumbnail.encodedBytes == small.count)
        Swag.require(thumbnail.image.width == 1 and thumbnail.image.height == 1)
    }
}

#test
{
    let large = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let small = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let file  = makeMrwFixture(large.toSlice(), small.toSlice(), false, true)
    let image = expect Image.decode("fallback.mrw", file.toSlice())
    Swag.require(image.width == 1 and image.height == 1)

    let broken = makeMrwFixture(large.toSlice(), small.toSlice()[0 until 0], false, true)
    var outcome: Swag.Error
    discard catch Image.decode("invalid.mrw", broken.toSlice()) into outcome
    Swag.require(outcome.value() is InvalidFormatError)

    discard catch Image.decode("truncated.mrw", file.toSlice()[0 until file.count - 1]) into outcome
    Swag.require(outcome.value() is InvalidFormatError)
}

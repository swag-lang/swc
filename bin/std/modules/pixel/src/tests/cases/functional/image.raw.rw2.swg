#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

private func writeRw2TestField(writer: *ByteStream, tag, kind: u16, count, value: u32)
{
    writer.writeLittleEndian(tag)
    writer.writeLittleEndian(kind)
    writer.writeLittleEndian(count)
    writer.writeLittleEndian(value)
}

private func addRw2TestThumbnail(jpeg, thumbnail: [..] const u8)->Array!{u8}
{
    var tiff: Array!{u8}
    const FirstDirectory  = 8_u32
    const NextDirectory   = FirstDirectory + 2 + 12 + 4
    const ThumbnailOffset = NextDirectory + 2 + 2 * 12 + 4
    var writer = ByteStream.openWrite(ref tiff)
    writer.writeLittleEndian(0x4949_u16)
    writer.writeLittleEndian(42_u16)
    writer.writeLittleEndian(FirstDirectory)
    writer.writeLittleEndian(1_u16)
    writeRw2TestField(ref writer, 0x0112, 3, 1, 6)
    writer.writeLittleEndian(NextDirectory)
    writer.writeLittleEndian(2_u16)
    writeRw2TestField(ref writer, 0x0201, 4, 1, ThumbnailOffset)
    writeRw2TestField(ref writer, 0x0202, 4, 1, cast(u32, thumbnail.count))
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(thumbnail)

    var result: #returntype
    writer = ByteStream.openWrite(ref result)
    const Marker:    [4] u8 = [0xFF, 0xD8, 0xFF, 0xE1]
    const Signature: [6] u8 = ['E'_u8, 'x', 'i', 'f', 0, 0]
    writer.writeBytes(Marker)
    writer.writeBigEndian(cast(u16, 2 + Signature.count + tiff.count))
    writer.writeBytes(Signature)
    writer.writeBytes(tiff.toSlice())
    writer.writeBytes(jpeg[2 until jpeg.count])
    return #move result
}

private func makeRw2TestFile(preview, largest: [..] const u8, padded = false, corrupt = false)->Array!{u8}
{
    const HeaderSize         = 24_u32
    const FirstJpeg          = HeaderSize + 2 + 3 * 12 + 4
    const Signature: [16] u8 = [0x88, 0xE7, 0x74, 0xD8, 0xF8, 0x25, 0x1D, 0x4D, 0x94, 0x7A, 0x6E, 0x77, 0x82, 0x2B, 0x5D, 0x6A]
    let padding = padded ? (512 - largest.count % 512) % 512 : 0_u64
    var result: #returntype
    var writer  = ByteStream.openWrite(ref result)
    writer.writeLittleEndian(0x00554949_u32)
    writer.writeLittleEndian(HeaderSize)
    writer.writeBytes(Signature)
    writer.writeLittleEndian(3_u16)
    writeRw2TestField(ref writer, 0x002E, 7, cast(u32, preview.count), FirstJpeg)
    writeRw2TestField(ref writer, 0x0112, 3, 1, 6)
    writeRw2TestField(ref writer, 0x0127, 7, cast(u32, largest.count + padding), corrupt ? Swag.U32.Max : FirstJpeg + cast(u32, preview.count))
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(preview)
    writer.writeBytes(largest)
    for padding
    {
        writer.writeLittleEndian(0xA6_u8)
    }

    return #move result
}

#test
{
    let largest = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let medium  = expect File.readAllBytes(getTestFixturePath("h2v1.jpg"))
    let small   = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let preview = addRw2TestThumbnail(medium.toSlice(), small.toSlice())
    let file    = makeRw2TestFile(preview.toSlice(), largest.toSlice(), padded: true)
    let name    = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-rw2-%.Rw2", Guid128.random()))
    defer discard catch File.delete(name)
    expect File.writeAllBytes(name, file.toSlice())

    Swag.require(Raw.hasRw2Magic(file.toSlice()) and Image.canLoad("camera.RW2"))
    let full   = expect Raw.loadPreview(name)
    let source = expect Image.decode("largest.jpg", largest.toSlice())
    Swag.require(full.orientation == 6 and full.encodedBytes == largest.count)
    Swag.require(full.image.width == 1024 and
                 full.image.height == 768 and
                 full.image.pixels.count == source.pixels.count)
    Swag.require(Memory.compare(full.image.pixels.storage(), source.pixels.storage(), source.pixels.count) == 0)
    let selected = expect Raw.loadPreview(name, preferredSide: 600)
    Swag.require(selected.orientation == 6 and selected.image.width == 660 and selected.image.height == 441)
    let leica = expect Image.decode("camera.RWL", file.toSlice())
    Swag.require(Raw.matchesFileName("camera.RWL") and Image.canLoad("camera.RWL"))
    Swag.require(leica.width == full.image.width and leica.height == full.image.height)
    Swag.require(Memory.compare(leica.pixels.storage(), full.image.pixels.storage(), leica.pixels.count) == 0)

    let thumbnail = expect Raw.loadPreview(name, preferredSide: 1)
    Swag.require(thumbnail.orientation == 6 and thumbnail.image.width == 1 and thumbnail.image.height == 1)
    Swag.require(thumbnail.encodedBytes == small.count)
}

#test
{
    let first   = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let largest = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let invalid = makeRw2TestFile(first.toSlice(), largest.toSlice(), corrupt: true)
    let preview = expect Image.decode("damaged.rw2", invalid.toSlice())
    Swag.require(preview.width == 1 and preview.height == 1)

    let noImage   = first.toSlice()[0 until 0]
    let truncated = makeRw2TestFile(noImage, largest.toSlice()[0 until largest.count - 2])
    var invalidJpeg: Swag.Error
    catch { discard try Image.decode("truncated.rw2", truncated.toSlice()) } into invalidJpeg
    Swag.require(invalidJpeg.value() is InvalidFormatError)

    let empty = makeRw2TestFile(noImage, noImage)
    var missing: Swag.Error
    catch { discard try Image.decode("empty.rw2", empty.toSlice()) } into missing
    Swag.require(missing.value() is UnsupportedFormatError)
}

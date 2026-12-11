#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

private func writeCr3TestBox(writer: *ByteStream, kind: u32, payload: [..] const u8, extended = false)
{
    writer.writeBigEndian(extended ? 1_u32 : cast(u32, 8 + payload.count))
    writer.writeBigEndian(kind)
    if extended
    {
        writer.writeBigEndian(16 + payload.count)
    }

    writer.writeBytes(payload)
}

private func wrapCr3TestBox(kind: u32, payload: [..] const u8)->Array!{u8}
{
    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writeCr3TestBox(ref writer, kind, payload)
    return #move result
}

private func makeCr3TestFile(jpeg, preview: [..] const u8, extended, wrongOffset: bool)->Array!{u8}
{
    var result: #returntype
    var file = ByteStream.openWrite(ref result)
    const Brand: [8] u8 = ['c'_u8, 'r', 'x', ' ', 0, 0, 0, 0]
    writeCr3TestBox(ref file, 0x66747970, Brand, extended)     // ftyp
    let mediaStart = file.position() + (extended ? 16 : 8)
    writeCr3TestBox(ref file, 0x6D646174, jpeg, extended)     // mdat

    var chunks: Array!{u8}
    var writer = ByteStream.openWrite(ref chunks)
    writer.writeBigEndian(0_u32)
    writer.writeBigEndian(1_u32)
    let offset = wrongOffset ? 0_u64 : mediaStart
    if extended
    {
        writer.writeBigEndian(offset)
    }
    else
    {
        writer.writeBigEndian(cast(u32, offset))
    }

    var description: Array!{u8}
    writer = ByteStream.openWrite(ref description)
    writer.writeBigEndian(0_u32)
    writer.writeBigEndian(1_u32)
    writer.writeBigEndian(102_u32)     // CRAW header, 82-byte entry, and 12-byte JPEG box.
    writer.writeBigEndian(0x43524157_u32)
    var visualHeader: [82] u8
    visualHeader[7] = 1
    writer.writeBytes(visualHeader)
    writer.writeBigEndian(12_u32)
    writer.writeBigEndian(0x4A504547_u32)
    writer.writeBigEndian(0_u32)

    var tables: Array!{u8}
    writer = ByteStream.openWrite(ref tables)
    writeCr3TestBox(ref writer, 0x73747364, description.toSlice())     // stsd
    writeCr3TestBox(ref writer, extended ? 0x636F3634_u32 : 0x7374636F_u32, chunks.toSlice())     // co64 or stco
    const OneSample: [20] u8 = [0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1, 0, 0, 0, 1]
    writeCr3TestBox(ref writer, 0x73747363, OneSample)     // stsc
    var sizes: Array!{u8}
    var sizeWriter = ByteStream.openWrite(ref sizes)
    sizeWriter.writeBigEndian(0_u32)
    sizeWriter.writeBigEndian(cast(u32, jpeg.count))     // Fixed-size sample.
    sizeWriter.writeBigEndian(1_u32)
    writeCr3TestBox(ref writer, 0x7374737A, sizes.toSlice())     // stsz

    let table = wrapCr3TestBox(0x7374626C, tables.toSlice())     // stbl
    let info  = wrapCr3TestBox(0x6D696E66, table.toSlice())      // minf
    let media = wrapCr3TestBox(0x6D646961, info.toSlice())       // mdia
    var movie: Array!{u8}
    writer = ByteStream.openWrite(ref movie)
    writeCr3TestBox(ref writer, 0x7472616B, media.toSlice())     // trak

    var metadata: Array!{u8}
    var metadataWriter = ByteStream.openWrite(ref metadata)
    const MetadataId:  [16] u8 = [0x85, 0xC0, 0xB6, 0x87, 0x82, 0x0F, 0x11, 0xE0, 0x81, 0x11, 0xF4, 0xCE, 0x46, 0x2B, 0x6A, 0x48]
    const Orientation: [26] u8 = ['I'_u8, 'I', 42, 0, 8, 0, 0, 0, 1, 0, 18, 1, 3, 0, 1, 0, 0, 0, 6, 0, 0, 0, 0, 0, 0, 0]
    metadataWriter.writeBytes(MetadataId)
    writeCr3TestBox(ref metadataWriter, 0x434D5431, Orientation)     // CMT1
    writeCr3TestBox(ref writer, 0x75756964, metadata.toSlice())      // uuid
    writeCr3TestBox(ref file, 0x6D6F6F76, movie.toSlice())           // moov

    var previewBox: Array!{u8}
    writer = ByteStream.openWrite(ref previewBox)
    writer.writeBigEndian(0_u64)
    writer.writeBigEndian(0_u32)
    writer.writeBigEndian(cast(u32, preview.count))
    writer.writeBytes(preview)
    writer.writeBigEndian(0_u16)     // Padding outside the declared JPEG.
    var previewUuid: Array!{u8}
    writer = ByteStream.openWrite(ref previewUuid)
    const PreviewId: [16] u8 = [0xEA, 0xF4, 0x2B, 0x5E, 0x1C, 0x98, 0x4B, 0x88, 0xB9, 0xFB, 0xB7, 0xDC, 0x40, 0x6E, 0x4D, 0x16]
    writer.writeBytes(PreviewId)
    writer.writeBigEndian(1_u64)
    writeCr3TestBox(ref writer, 0x50525657, previewBox.toSlice())     // PRVW
    writeCr3TestBox(ref file, 0x75756964, previewUuid.toSlice())      // uuid
    return #move result
}

#test
{
    let large = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let small = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    for index in 2
    {
        let file = makeCr3TestFile(large.toSlice(), small.toSlice(), index != 0, false)
        Swag.require(Raw.hasCr3Brand(file.toSlice()))
        let largest = expect Raw.findCr3Preview(file.toSlice(), 0)
        Swag.require(largest.orientation == 6 and largest.jpeg.width == 660 and largest.jpeg.height == 441)
        Swag.require(file.toSlice()[largest.data.offset until largest.data.offset + largest.data.length] == large.toSlice())
        let smallest = expect Raw.findCr3Preview(file.toSlice(), 1)
        Swag.require(smallest.orientation == 6 and smallest.jpeg.width == 1 and smallest.jpeg.height == 1)
        Swag.require(file.toSlice()[smallest.data.offset until smallest.data.offset + smallest.data.length] == small.toSlice())
        Swag.require((expect Raw.findCr3Preview(file.toSlice(), 2)).data.offset == largest.data.offset)
    }
}

#test
{
    let jpeg  = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let wrong = makeCr3TestFile(jpeg.toSlice(), jpeg.toSlice(), true, true)
    var offsetError: Swag.Error
    catch { discard try Raw.findCr3Preview(wrong.toSlice(), 0) } into offsetError
    Swag.require(offsetError.value() is InvalidFormatError)

    let valid = makeCr3TestFile(jpeg.toSlice(), jpeg.toSlice(), true, false)
    var headerError: Swag.Error
    catch { discard try Raw.findCr3Preview(valid.toSlice()[0 until 12], 0) } into headerError
    Swag.require(headerError.value() is InvalidFormatError)
}

#test
{
    let large    = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let small    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let file     = makeCr3TestFile(large.toSlice()[0 until large.count - 2], small.toSlice(), false, false)
    let selected = expect Raw.findCr3Preview(file.toSlice(), 0)
    Swag.require(selected.jpeg.width == 1 and selected.jpeg.height == 1)
}

#test
{
    let jpeg   = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    var file   = makeCr3TestFile(jpeg.toSlice(), jpeg.toSlice(), false, false)
    var writer = ByteStream.openWrite(ref file)
    writer.setPosition(file.count)
    for 16384
    {
        writer.writeBigEndian(8_u32)
        writer.writeBigEndian(0x66726565_u32)     // free
    }

    var budgetError: Swag.Error
    catch { discard try Raw.findCr3Preview(file.toSlice(), 0) } into budgetError
    Swag.require(budgetError.value() is UnsupportedFormatError)
}

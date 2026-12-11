#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

const X3fTestPadding = 24

func writeX3fTestImage(writer: *ByteStream, jpeg: [..] const u8, width, height: u32)
{
    writer.writeLittleEndian(0x69434553_u32)     // SECi
    writer.writeLittleEndian(0x00020000_u32)
    writer.writeLittleEndian(2_u32)      // Processed preview.
    writer.writeLittleEndian(18_u32)     // JPEG.
    writer.writeLittleEndian(width)
    writer.writeLittleEndian(height)
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(jpeg)
    var padding: [X3fTestPadding] u8
    writer.writeBytes(padding)
}

func makeX3fTestFile(jpeg, thumbnail: [..] const u8, version: u32, rotation: u32)->Array!{u8}
{
    let modern = version >> 16 >= 4
    let header = modern ? 768_u32 : 424_u32
    var result: #returntype
    result.resize(header)
    var writer = ByteStream.openWrite(ref result)
    writer.writeLittleEndian(0x62564F46_u32)     // FOVb
    writer.writeLittleEndian(version)
    writer.setPosition(modern ? 48 : 36)
    writer.writeLittleEndian(rotation)

    writer.setPosition(header)
    writeX3fTestImage(ref writer, jpeg, 660, 441)
    let secondImage = cast(u32, writer.position())
    writeX3fTestImage(ref writer, thumbnail, 1, 1)
    let directory = cast(u32, writer.position())

    writer.writeLittleEndian(0x64434553_u32)     // SECd
    writer.writeLittleEndian(0x00020000_u32)
    writer.writeLittleEndian(2_u32)
    writer.writeLittleEndian(header)
    writer.writeLittleEndian(secondImage - header)
    writer.writeLittleEndian(0x32414D49_u32)     // IMA2
    writer.writeLittleEndian(secondImage)
    writer.writeLittleEndian(directory - secondImage)
    writer.writeLittleEndian(0x47414D49_u32)     // IMAG
    writer.writeLittleEndian(directory)
    return #move result
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v1.jpg"))
    let thumb    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let main     = expect Image.decode("main.jpg", jpeg.toSlice())
    let small    = expect Image.decode("small.jpg", thumb.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-x3f-%.X3f", Guid128.random()))
    defer discard catch File.delete(fileName)

    Swag.require(Raw.matchesFileName(fileName) and Image.canLoad(fileName))
    for version in [0x00030000_u32, 0x00040001]
    {
        let file = makeX3fTestFile(jpeg.toSlice(), thumb.toSlice(), version, 90)
        expect File.writeAllBytes(fileName, file.toSlice())
        let largest = expect Raw.loadPreview(fileName)
        Swag.require(largest.orientation == 6 and
                     largest.image.width == main.width and
                     largest.image.height == main.height)
        Swag.require(largest.encodedBytes == jpeg.count + X3fTestPadding and largest.image.pixels.toSlice() == main.pixels.toSlice())

        let smallest = expect Raw.loadPreview(fileName, preferredSide: 1)
        Swag.require(smallest.orientation == 6 and smallest.encodedBytes == thumb.count + X3fTestPadding)
        Swag.require(smallest.image.width == small.width and smallest.image.height == small.height)
        Swag.require(smallest.image.pixels.toSlice() == small.pixels.toSlice())

        let defaultDecode = expect Image.load(fileName)
        Swag.require(defaultDecode.pixels.toSlice() == main.pixels.toSlice())
    }
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v1.jpg"))
    let thumb    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    var file     = makeX3fTestFile(jpeg.toSlice()[0 until jpeg.count - 2], thumb.toSlice(), 0x00030000, 270)
    let fallback = expect Raw.findX3fPreview(file.toSlice(), 0)
    Swag.require(fallback.jpeg.width == 1 and fallback.jpeg.height == 1 and fallback.orientation == 8)

    var trailer = ByteStream.openRead(file.toSlice())
    trailer.setPosition(file.count - 4)
    let directory = expect trailer.readLittleEndian!{u32}()

    var writer = ByteStream.openWrite(ref file)
    writer.setPosition(file.count - 4)
    writer.writeLittleEndian(Swag.U32.Max)
    var boundsError: Swag.Error
    discard catch Image.decode("bad-directory.x3f", file.toSlice()) into boundsError
    Swag.require(boundsError.value() is InvalidFormatError)

    writer.setPosition(file.count - 4)
    writer.writeLittleEndian(directory)
    writer.setPosition(cast(u64, directory) + 8)
    writer.writeLittleEndian(Swag.U32.Max)
    var countError: Swag.Error
    discard catch Image.decode("bad-count.x3f", file.toSlice()) into countError
    Swag.require(countError.value() is InvalidFormatError)

    writer.setPosition(cast(u64, directory) + 8)
    writer.writeLittleEndian(2_u32)
    writer.setPosition(cast(u64, directory) + 16)
    writer.writeLittleEndian(Swag.U32.Max)
    var sectionError: Swag.Error
    discard catch Image.decode("bad-section.x3f", file.toSlice()) into sectionError
    Swag.require(sectionError.value() is InvalidFormatError)
}

const SigmaTestMakerOffset = 56
const SigmaTestImageOffset = 96

func insertSigmaTestExif(jpeg, preview: [..] const u8)->Array!{u8}
{
    func writeEntry(writer: *ByteStream, tag, type: u16, count, value: u32)
    {
        writer.writeLittleEndian(tag)
        writer.writeLittleEndian(type)
        writer.writeLittleEndian(count)
        writer.writeLittleEndian(value)
    }

    const Exif: [6] u8  = ['E', 'x', 'i', 'f', 0, 0]
    const Note: [10] u8 = ['S', 'I', 'G', 'M', 'A', 0, 0, 0, 0, 3]
    var result: #returntype
    var writer = ByteStream.openWrite(ref result)
    writer.writeBigEndian(0xFFD8_u16)
    writer.writeBigEndian(0xFFE1_u16)
    writer.writeBigEndian(cast(u16, 2 + Exif.count + SigmaTestImageOffset + preview.count))
    writer.writeBytes(Exif)
    writer.writeLittleEndian(0x002A4949_u32)
    writer.writeLittleEndian(8_u32)

    writer.writeLittleEndian(2_u16)
    writeEntry(ref writer, 0x0112, 3, 1, 6)
    writeEntry(ref writer, 0x8769, 4, 1, 38)
    writer.writeLittleEndian(0_u32)

    writer.writeLittleEndian(1_u16)
    writeEntry(ref writer, 0x927C, 7, SigmaTestImageOffset - SigmaTestMakerOffset, SigmaTestMakerOffset)
    writer.writeLittleEndian(0_u32)

    writer.writeBytes(Note)
    writer.writeLittleEndian(2_u16)
    writeEntry(ref writer, 0x001C, 4, 1, SigmaTestImageOffset)
    writeEntry(ref writer, 0x001D, 4, 1, cast(u32, preview.count))
    writer.writeLittleEndian(0_u32)
    writer.writeBytes(preview)
    writer.writeBytes(jpeg[2 until jpeg.count])
    return #move result
}

#test
{
    let jpeg  = expect File.readAllBytes(getTestFixturePath("h2v2.jpg"))
    let thumb = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let mid   = Image.create(640, 480, .BGR8)
    Swag.memset(mid.pixels.storage(), 128, mid.pixels.count)
    let preview = expect mid.encodeToBytes("preview.jpg")

    let exifJpeg  = insertSigmaTestExif(jpeg.toSlice(), preview.toSlice())
    var file      = makeX3fTestFile(exifJpeg.toSlice(), thumb.toSlice(), 0x00040001, 90)
    let candidate = expect Raw.findX3fPreview(file.toSlice(), 640)
    Swag.require(candidate.jpeg.width == 640 and candidate.jpeg.height == 480 and candidate.orientation == 6)
    Swag.require(file.toSlice()[candidate.data.offset until candidate.data.offset + candidate.data.length] == preview.toSlice())

    // The preview offset is relative to the TIFF at 768 + 28 + 12, and must stay in that APP1 segment.
    var writer = ByteStream.openWrite(ref file)
    writer.setPosition(768 + 28 + 12 + SigmaTestMakerOffset + 20)
    writer.writeLittleEndian(Swag.U32.Max)
    let fallback = expect Raw.findX3fPreview(file.toSlice(), 640)
    Swag.require(fallback.jpeg.width == 1024 and fallback.jpeg.height == 768 and fallback.orientation == 6)
}

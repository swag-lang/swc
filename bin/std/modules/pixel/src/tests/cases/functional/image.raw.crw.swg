#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

const CrwTestHeaderBytes = 26_u32

func writeCrwTestInteger!{T}(writer: *ByteStream, value: T, littleEndian: bool)
{
    if littleEndian
    {
        writer.writeLittleEndian(value)
    }
    else
    {
        writer.writeBigEndian(value)
    }
}

func writeCrwTestRecord(writer: *ByteStream, tag: u16, size, offset: u32, littleEndian: bool)
{
    writeCrwTestInteger(writer, tag, littleEndian)
    writeCrwTestInteger(writer, size, littleEndian)
    writeCrwTestInteger(writer, offset, littleEndian)
}

func makeCrwTestFile(jpeg, thumbnail: [..] const u8, rotation: s32, littleEndian: bool)->Array!{u8}
{
    const Signature: [8] u8 = ['H', 'E', 'A', 'P', 'C', 'C', 'D', 'R']
    var result: #returntype
    result.resize(CrwTestHeaderBytes)
    var writer = ByteStream.openWrite(ref result)
    writer.writeBigEndian(littleEndian ? 0x4949_u16 : 0x4D4D_u16)
    writeCrwTestInteger(ref writer, CrwTestHeaderBytes, littleEndian)
    writer.writeBytes(Signature)
    writeCrwTestInteger(ref writer, 0x00010002_u32, littleEndian)

    writer.setPosition(CrwTestHeaderBytes)
    writer.writeBytes(jpeg)
    let thumbnailOffset = cast(u32, writer.position()) - CrwTestHeaderBytes
    writer.writeBytes(thumbnail)
    if writer.position() & 1
    {
        writer.writeBigEndian(0_u8)
    }

    let childOffset = cast(u32, writer.position()) - CrwTestHeaderBytes
    var imageInfo: [12] u8
    writer.writeBytes(imageInfo)
    writeCrwTestInteger(ref writer, rotation, littleEndian)
    writeCrwTestInteger(ref writer, 1_u16, littleEndian)
    writeCrwTestRecord(ref writer, 0x1810, 16, 0, littleEndian)
    writeCrwTestInteger(ref writer, 16_u32, littleEndian)

    let directory = cast(u32, writer.position()) - CrwTestHeaderBytes
    writeCrwTestInteger(ref writer, 3_u16, littleEndian)
    writeCrwTestRecord(ref writer, 0x2007, cast(u32, jpeg.count), 0, littleEndian)
    writeCrwTestRecord(ref writer, 0x2008, cast(u32, thumbnail.count), thumbnailOffset, littleEndian)
    writeCrwTestRecord(ref writer, 0x300A, directory - childOffset, childOffset, littleEndian)
    writeCrwTestInteger(ref writer, directory, littleEndian)
    return #move result
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v1.jpg"))
    let thumb    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let main     = expect Image.decode("main.jpg", jpeg.toSlice())
    let small    = expect Image.decode("small.jpg", thumb.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-crw-%.CrW", Guid128.random()))
    defer discard catch File.delete(fileName)

    Swag.require(Raw.matchesFileName(fileName) and Image.canLoad(fileName))
    for littleEndian in [true, false]
    {
        let file = makeCrwTestFile(jpeg.toSlice(), thumb.toSlice(), -90, littleEndian)
        expect File.writeAllBytes(fileName, file.toSlice())
        let largest = expect Raw.loadPreview(fileName)
        Swag.require(largest.orientation == 8 and largest.encodedBytes == jpeg.count)
        Swag.require(largest.image.width == main.width and largest.image.height == main.height)
        Swag.require(largest.image.pixels.toSlice() == main.pixels.toSlice())

        let smallest = expect Raw.loadPreview(fileName, preferredSide: 1)
        Swag.require(smallest.orientation == 8 and smallest.encodedBytes == thumb.count)
        Swag.require(smallest.image.width == small.width and smallest.image.height == small.height)
        Swag.require(smallest.image.pixels.toSlice() == small.pixels.toSlice())
        Swag.require((expect Image.load(fileName)).pixels.toSlice() == main.pixels.toSlice())
    }
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h2v1.jpg"))
    let thumb    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    var file     = makeCrwTestFile(jpeg.toSlice()[0 until jpeg.count - 2], thumb.toSlice(), 90, true)
    let fallback = expect Raw.findCrwPreview(file.toSlice(), 0)
    Swag.require(fallback.jpeg.width == 1 and fallback.jpeg.height == 1 and fallback.orientation == 6)

    var trailer = ByteStream.openRead(file.toSlice())
    trailer.setPosition(file.count - 4)
    let directory = CrwTestHeaderBytes + expect trailer.readLittleEndian!{u32}()

    var writer = ByteStream.openWrite(ref file)
    writer.setPosition(directory + 2 + 6)
    writer.writeLittleEndian(Swag.U32.Max)
    var rangeError: Swag.Error
    discard catch Image.decode("bad-bound.crw", file.toSlice()) into rangeError
    Swag.require(rangeError.value() is InvalidFormatError)

    // Image-like bytes in a sensor record do not qualify as a preview.
    writer.setPosition(directory + 2)
    writer.writeLittleEndian(0x2005_u16)
    writer.setPosition(directory + 2 + 10)
    writer.writeLittleEndian(0x2005_u16)
    var missing: Swag.Error
    discard catch Image.decode("sensor-only.crw", file.toSlice()) into missing
    Swag.require(missing.value() is UnsupportedFormatError)
}

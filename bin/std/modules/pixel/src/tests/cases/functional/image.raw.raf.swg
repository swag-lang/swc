#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors

const RafTestHeaderBytes         = 148
const RafTestThumbnailTiffOffset = 68

func makeRafTestFile(jpeg, thumbnail: [..] const u8, thumbnailOrientation = 0_u16)->Array!{u8}
{
    const Signature:            [16] u8 = ['F', 'U', 'J', 'I', 'F', 'I', 'L', 'M', 'C', 'C', 'D', '-', 'R', 'A', 'W', ' ']
    const Identifier:           [6] u8  = ['E', 'x', 'i', 'f', 0, 0]
    const Primary:              [26] u8 = ['M', 'M', 0, 42, 0, 0, 0, 8, 0, 1, 0x01, 0x12, 0, 3, 0, 0, 0, 1, 0, 6, 0, 0, 0, 0, 0, 26]
    const ThumbnailOrientation: [10] u8 = [0, 3, 0x01, 0x12, 0, 3, 0, 0, 0, 1]
    const ThumbnailOffsetTag:   [8] u8  = [0x02, 0x01, 0, 4, 0, 0, 0, 1]
    const ThumbnailLengthTag:   [8] u8  = [0x02, 0x02, 0, 4, 0, 0, 0, 1]

    let exifLength = Identifier.count + RafTestThumbnailTiffOffset + thumbnail.count
    var result: #returntype
    result.resize(RafTestHeaderBytes)
    var writer = ByteStream.openWrite(ref result)
    writer.writeBytes(Signature)
    writer.setPosition(84)
    writer.writeBigEndian(RafTestHeaderBytes)
    writer.writeBigEndian(cast(u32, jpeg.count + 4 + exifLength))
    writer.setPosition(RafTestHeaderBytes)
    writer.writeBigEndian(0xFFD8_u16)
    writer.writeBigEndian(0xFFE1_u16)
    writer.writeBigEndian(cast(u16, 2 + exifLength))
    writer.writeBytes(Identifier)
    writer.writeBytes(Primary)
    writer.writeBytes(ThumbnailOrientation)
    writer.writeBigEndian(thumbnailOrientation)
    writer.writeBigEndian(0_u16)
    writer.writeBytes(ThumbnailOffsetTag)
    writer.writeBigEndian(RafTestThumbnailTiffOffset)
    writer.writeBytes(ThumbnailLengthTag)
    writer.writeBigEndian(cast(u32, thumbnail.count))
    writer.writeBigEndian(0_u32)
    writer.writeBytes(thumbnail)
    writer.writeBytes(jpeg[2 until jpeg.count])
    return #move result
}

#test
{
    let jpeg     = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let thumb    = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    let main     = expect Image.decode("main.jpg", jpeg.toSlice())
    let small    = expect Image.decode("small.jpg", thumb.toSlice())
    let fileName = Path.combine(Env.getSpecialDirectory(.Temp), Format.toString("swag-raf-%.RaF", Guid128.random()))
    defer discard catch File.delete(fileName)

    Swag.require(Raw.matchesFileName(fileName) and Image.canLoad(fileName))
    for orientation in [0_u16, 8]
    {
        let file = makeRafTestFile(jpeg.toSlice(), thumb.toSlice(), orientation)
        expect File.writeAllBytes(fileName, file.toSlice())
        let largest = expect Raw.loadPreview(fileName)
        Swag.require(largest.orientation == 6 and
                     largest.image.width == main.width and
                     largest.image.height == main.height)
        Swag.require(largest.image.pixels.toSlice() == main.pixels.toSlice())

        let smallest = expect Raw.loadPreview(fileName, preferredSide: 1)
        Swag.require(smallest.orientation == (orientation ? orientation : 6) and smallest.encodedBytes == thumb.count)
        Swag.require(smallest.image.width == small.width and smallest.image.height == small.height)
        Swag.require(smallest.image.pixels.toSlice() == small.pixels.toSlice())

        let defaultDecode = expect Image.load(fileName)
        Swag.require(defaultDecode.pixels.toSlice() == main.pixels.toSlice())
        let requestedSize = expect Raw.loadPreview(fileName, {decodePixels: false}, preferredSide: 2)
        Swag.require(requestedSize.image.width == main.width and not requestedSize.image.pixels.count)
    }
}

#test
{
    let jpeg    = expect File.readAllBytes(getTestFixturePath("h1v1.jpg"))
    let small   = expect File.readAllBytes(getTestFixturePath("pillow-gray-1x1.jpg"))
    var file    = makeRafTestFile(jpeg.toSlice(), small.toSlice())
    let initial = expect Raw.findRafPreview(file.toSlice(), 0)
    Swag.require(initial.jpeg.width == 660 and initial.jpeg.height == 441)

    // The small JPEG's last byte lies outside the APP1 segment, inside the main JPEG.
    var writer = ByteStream.openWrite(ref file)
    writer.setPosition(RafTestHeaderBytes + 12 + RafTestThumbnailTiffOffset - 8)
    writer.writeBigEndian(cast(u32, small.count + 1))
    let selected = expect Raw.findRafPreview(file.toSlice(), 1)
    Swag.require(selected.data.offset == initial.data.offset and selected.data.length == initial.data.length)

    writer.setPosition(RafTestHeaderBytes + 12 + RafTestThumbnailTiffOffset - 8)
    writer.writeBigEndian(cast(u32, small.count))
    file[file.count - 1] = 0
    let fallback = expect Image.decode("truncated.raf", file.toSlice())
    Swag.require(fallback.width == 1 and fallback.height == 1)

    writer.setPosition(84)
    writer.writeBigEndian(Swag.U32.Max)
    var boundsError: Swag.Error
    discard catch Image.decode("bad-offset.raf", file.toSlice()) into boundsError
    Swag.require(boundsError.value() is InvalidFormatError)

    var headerError: Swag.Error
    discard catch Image.decode("short.raf", file.toSlice()[0 until 84]) into headerError
    Swag.require(headerError.value() is InvalidFormatError)
}

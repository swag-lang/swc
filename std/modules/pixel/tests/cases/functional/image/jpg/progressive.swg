#global #[Swag.StrictSafety]
using Swag, Core

private func checkJpegScanCount(bytes: [..] const u8, progressive: bool, scanCount: u32)
{
    var scans: u32
    var foundFrame = false
    for index in bytes.count - 1 where bytes[index] == 0xFF
    {
        switch bytes[index + 1]
        {
        case 0xC0, 0xC2:
            Swag.require(bytes[index + 1] == (progressive ? 0xC2 : 0xC0))
            foundFrame = true

        case 0xDA:
            scans += 1
        }
    }

    Swag.require(foundFrame and scans == scanCount)
}

#test
{
    const Sizes: [7, 2] s32 = [[1, 1], [1, 37], [37, 1], [8, 9], [9, 8], [16, 16], [35, 19]]
    for size in 7
    {
        let width  = Sizes[size, 0]
        let height = Sizes[size, 1]
        var image  = Image.create(width, height, .RGBA8)
        for i in cast(u64, width) * cast(u64, height)
        {
            let pixel = image.pixels.toSlice()[i * 4 until image.pixels.count]
            pixel[0] = cast(u8, ((i * 13 + 19) & 255))
            pixel[1] = cast(u8, ((i * 37 + 23) & 255))
            pixel[2] = cast(u8, ((i * 71 + 43) & 255))
            pixel[3] = cast(u8, (i & 255))
        }

        for chroma in [Jpg.EncodeChromaMode.Yuv444, .Yuv422, .Yuv420]
        {
            let sequential  = expect image.encodeToBytes("photo.jpg", Jpg.EncodeOptions{quality: 100, chroma: chroma})
            let progressive = expect image.encodeToBytes("photo.jpg", Jpg.EncodeOptions{quality: 100, chroma: chroma, progressive: true})
            checkJpegScanCount(sequential.toSlice(), false, 1)
            checkJpegScanCount(progressive.toSlice(), true, 4)
            let first  = expect Image.decode("photo.jpg", sequential.toSlice())
            let second = expect Image.decode("photo.jpg", progressive.toSlice())
            Swag.require(first.width == second.width and first.height == second.height)
            Swag.require(Slice.equals(first.pixels.toSlice(), second.pixels.toSlice()))
        }
    }
}

#test
{
    var image = Image.create(29, 19, .Gray8)
    for i in image.pixels.count
    {
        image.pixels[i] = cast(u8, ((i * 151 + 31) & 255))
    }

    let sequential  = expect image.encodeToBytes("gray.jpg", Jpg.EncodeOptions{quality: 93})
    let progressive = expect image.encodeToBytes("gray.jpg", Jpg.EncodeOptions{quality: 93, progressive: true})
    checkJpegScanCount(sequential.toSlice(), false, 1)
    checkJpegScanCount(progressive.toSlice(), true, 2)
    let options = DecodeOptions{keepJpegGrayscale: true}
    let first   = expect Image.decode("gray.jpg", sequential.toSlice(), options)
    let second  = expect Image.decode("gray.jpg", progressive.toSlice(), options)
    Swag.require(first.pixelFormat == .Gray8 and second.pixelFormat == .Gray8)
    Swag.require(first.width == second.width and first.height == second.height)
    Swag.require(Slice.equals(first.pixels.toSlice(), second.pixels.toSlice()))
}

#test
{
    var image = Image.create(9, 17, .RGB8)
    var record: ImageMetadata
    record.signature = 1
    record.tag       = "Progressive"
    record.value.add(42)
    image.metadata.add(record)

    let packet  = expect image.encodeToBytes("tagged.jpg", Jpg.EncodeOptions{progressive: true})
    let decoded = expect Image.decode("tagged.jpg", packet.toSlice(), {decodeMetadata: true})
    Swag.require(decoded.metadata.count == 1)
    Swag.require(decoded.metadata[0].opCompare(record) == 0)
}

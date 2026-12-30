#global #[Swag.StrictSafety]
using Swag, Core

#test
{
    for format in [PixelFormat.Gray8, .GrayAlpha8]
    {
        for dimensions in [{width: 17, height: 7}, {width: 33, height: 35}, {width: 647, height: 137}]
        {
            let width    = dimensions.width
            let height   = dimensions.height
            var image    = Image.create(width, height, format)
            let data     = image.pixels.toSlice()
            let channels = cast(u64, image.bytesPerPixel)
            for y in height
            {
                let row = data[y * image.rowStride until data.count]
                for x in width
                {
                    let pixel = row[channels * cast(u64, x) until row.count]
                    pixel[0] = cast(u8, ((x / 3 + y / 2 + x * y / 128) & 255))
                    if format == .GrayAlpha8
                    {
                        pixel[1] = cast(u8, ((29 * x + 17 * y) & 255))
                    }
                }
            }

            let expected = image.convertedTo(.RGBA8)
            let encoded  = expect image.encodeToBytes("grayscale.webp")
            let decoded  = expect Image.decode("grayscale.webp", encoded.toSlice())
            Swag.require(decoded.width == width and decoded.height == height and decoded.pixelFormat == .RGBA8)
            Swag.require(decoded.byteCount == expected.byteCount)
            Swag.require(Slice.equals(decoded.pixels.toSlice(), expected.pixels.toSlice()))
        }
    }
}

#[Swag.TestTag("stress")]
#test
{
    const Width  = 1025
    const Height = 1025
    var image = Image.create(Width, Height, .GrayAlpha8)
    let data  = pixelValues!{u16}(image.pixels.toSlice())
    for index in Width * Height
    {
        data[index] = 0x752D
    }

    let solid = expect image.encodeToBytes("solid-gray-alpha.webp")
    Swag.require(solid.count == 32)
    let decodedSolid  = expect Image.decode("solid-gray-alpha.webp", solid.toSlice())
    let expectedSolid = image.convertedTo(.RGBA8)
    Swag.require(decodedSolid.width == Width and decodedSolid.height == Height)
    Swag.require(Slice.equals(decodedSolid.pixels.toSlice(), expectedSolid.pixels.toSlice()))

    data[Width * Height - 2] = 0x00C9
    let mixed         = expect image.encodeToBytes("mostly-solid-gray-alpha.webp")
    let decodedMixed  = expect Image.decode("mostly-solid-gray-alpha.webp", mixed.toSlice())
    let expectedMixed = image.convertedTo(.RGBA8)
    Swag.require(decodedMixed.width == Width and decodedMixed.height == Height)
    Swag.require(Slice.equals(decodedMixed.pixels.toSlice(), expectedMixed.pixels.toSlice()))
}

#[Swag.TestTag("stress")]
#test
{
    const Width  = 2051
    const Height = 2951
    for format in [PixelFormat.Gray8, .GrayAlpha8]
    {
        var image    = Image.create(Width, Height, format)
        let data     = image.pixels.toSlice()
        let channels = cast(u64, image.bytesPerPixel)
        for y in Height
        {
            let row = data[y * image.rowStride until data.count]
            for x in Width
            {
                let pixel = row[channels * cast(u64, x) until row.count]
                pixel[0] = cast(u8, ((x / 3 + y + (x * y / 128) % 17) & 255))
                if format == .GrayAlpha8
                {
                    pixel[1] = cast(u8, ((37 * x + y) & 255))
                }
            }
        }

        let expected = image.convertedTo(.RGBA8)
        let encoded  = expect image.encodeToBytes("large-grayscale.webp")
        Swag.require(encoded.count > 25 and (encoded[25] & 7) == 1)
        let decoded = expect Image.decode("large-grayscale.webp", encoded.toSlice())
        Swag.require(decoded.width == Width and decoded.height == Height and decoded.pixelFormat == .RGBA8)
        Swag.require(decoded.byteCount == expected.byteCount)
        Swag.require(Slice.equals(decoded.pixels.toSlice(), expected.pixels.toSlice()))
    }
}

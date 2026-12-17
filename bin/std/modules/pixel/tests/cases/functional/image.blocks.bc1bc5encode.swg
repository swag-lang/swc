#global private

// BC1 encodes opaque RGB and BC5 independently encodes red and green, even at partial blocks.
#test
{
    var image = Image.create(5, 7, .RGBA8)
    for y in 7
    {
        for x in 5
        {
            let at = (y * 5 + x) * 4
            image.pixels[at]     = x < 3 ? 255 : 0
            image.pixels[at + 1] = y < 4 ? 0 : 255
            image.pixels[at + 2] = 0
            image.pixels[at + 3] = 24
        }
    }

    let bc1 = expect CompressedTextureSource.encode(image, .BC1)
    let bc5 = expect CompressedTextureSource.encode(image, .BC5)
    Swag.require(bc1.data().count == 32 and bc5.data().count == 64)
    Swag.require(bc1.isTopDown() and bc5.isTopDown() and not bc1.hasAlpha and not bc5.hasAlpha)
    let colors   = expect bc1.decode()
    let channels = expect bc5.decode()
    for texel in 35
    {
        let at = texel * 4
        Swag.require(colors.pixels[at + 3] == 255 and channels.pixels[at + 3] == 255)
        Swag.require(channels.pixels[at] == image.pixels[at] and channels.pixels[at + 1] == image.pixels[at + 1])
        Swag.require(channels.pixels[at + 2] == 0)
    }
}

// Varying alpha does not change the equal RGB565 endpoints or the zero indices.
#test
{
    var image = Image.create(4, 4, .RGBA8)
    for texel in 16
    {
        image.pixels[texel * 4]     = 255
        image.pixels[texel * 4 + 1] = 128
        image.pixels[texel * 4 + 2] = 0
        image.pixels[texel * 4 + 3] = cast(u8, texel * 17)
    }

    let encoded = expect CompressedTextureSource.encode(image, .BC1)
    let bytes   = encoded.data()
    Swag.require(bytes.count == 8)
    Swag.require(bytes[0] == 0 and bytes[1] == 0xFC and bytes[2] == 0 and bytes[3] == 0xFC)
    for index in 4 until 8
    {
        Swag.require(bytes[index] == 0)
    }
}

// A clipped right block must match an explicitly padded row. Odd widths also
// put the full blocks at different alignments on successive rows.
#test
{
    const Formats: [4] CompressedTextureFormat = [.BC1, .BC4, .BC5, .BC7]
    for width in 5 until 8
    {
        var image  = Image.create(cast(s32, width), 4, .RGBA8)
        var padded = Image.create(8, 4, .RGBA8)
        for y in 4
        {
            for x in 8
            {
                let column = x < width ? x : width - 1
                for channel in 4
                {
                    let value = cast(u8, (column * 17 + y * 31 + channel * 47) % 256)
                    padded.pixels[(y * 8 + x) * 4 + channel] = value
                    if x < width
                    {
                        image.pixels[(y * width + x) * 4 + channel] = value
                    }
                }
            }
        }

        for format in Formats
        {
            let actual   = expect CompressedTextureSource.encode(image, format)
            let expected = expect CompressedTextureSource.encode(padded, format)
            Swag.require(actual.data().count == expected.data().count)
            for byte, index in actual.data()
            {
                Swag.require(byte == expected.data()[index])
            }
        }
    }
}

// Cross a parallel run boundary and include partial blocks on both axes.
#test
{
    var image = Image.create(131, 9, .RGBA8)
    var blue  = Image.create(131, 9, .RGBA8)
    for pixel in 131 * 9
    {
        let at = pixel * 4
        image.pixels[at]     = cast(u8, (pixel * 11) & 255)
        image.pixels[at + 1] = cast(u8, (pixel * 19) & 255)
        image.pixels[at + 2] = cast(u8, (pixel * 31) & 255)
        image.pixels[at + 3] = 255
        blue.pixels[at]      = image.pixels[at + 2]
    }

    let xy        = expect CompressedTextureSource.encode(image, .BC5)
    let z         = expect CompressedTextureSource.encode(blue, .BC4)
    let planes    = expect CompressedTextureSource.encodeNormalPlanes(image)
    let converted = expect CompressedTextureSource.encodeNormalPlanes(image.convertedTo(.BGR8))
    Swag.require(planes.toSlice() == converted.toSlice())
    Swag.require(planes.toSlice()[0 until xy.data().count] == xy.data())
    Swag.require(planes.toSlice()[xy.data().count to ] == z.data())
}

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

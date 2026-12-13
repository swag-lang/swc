#global if #command == Swag.CompilerCommand.Test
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

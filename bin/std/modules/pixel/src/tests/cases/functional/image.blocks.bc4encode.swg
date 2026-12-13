#global if #command == Swag.CompilerCommand.Test
#global private

using Core

// BC4 preserves scalar coverage and row order on partial blocks. Other channels are discarded.
#test
{
    var image       = Image.create(5, 7, .RGBA8)
    let red: [7] u8 = [0, 0, 85, 85, 170, 170, 255]
    for y in 7
    {
        for x in 5
        {
            let index = (y * 5 + x) * 4
            image.pixels[index]     = red[y]
            image.pixels[index + 1] = 255
            image.pixels[index + 2] = 40
            image.pixels[index + 3] = 80
        }
    }

    let encoded = expect CompressedTextureSource.encode(image, .BC4)
    Swag.require(encoded.format == .BC4 and encoded.isTopDown() and not encoded.hasAlpha)
    Swag.require(encoded.width == 5 and encoded.height == 7 and encoded.data().count == 32)
    let decoded = expect encoded.decode()
    for y in 7
    {
        for x in 5
        {
            let index = (y * 5 + x) * 4
            let value = decoded.pixels[index]
            Swag.require(Math.abs(cast(s32, value) - red[y]) <= 17)
            Swag.require(decoded.pixels[index + 1] == value and decoded.pixels[index + 2] == value)
            Swag.require(decoded.pixels[index + 3] == 255)
        }
    }
}

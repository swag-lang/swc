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

// Compare every offset in every span to the decoder palette, including
// repeated entries and distances tied between two palette indices.
#test
{
    var slot = 0_u64
    for span in 256
    {
        let endpoints: [2] u8 = [cast(u8, span), 0]
        var palette: [8] u8
        TextureBlocks.alphaPalette(ref palette, endpoints.buffer)
        for value in 0 to span
        {
            var bestError = Swag.S32.Max
            var bestIndex = 0_u64
            for code, index in palette
            {
                let delta = cast(s32, value) - code
                if delta * delta < bestError
                {
                    bestError = delta * delta
                    bestIndex = index
                }
            }

            let fit = TextureBlocks.Bc4Fits[slot]
            Swag.require((fit & 7) == bestIndex and (fit >> 3) == bestError)
            slot += 1
        }
    }
}

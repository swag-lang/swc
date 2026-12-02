#global if #command == Swag.CompilerCommand.Test

using Swag, Core, Core.Errors

// WebP format dispatch selects a lossy VP8 stream and preserves bottom-up image geometry.
#test
{
    const Width  = 31
    const Height = 33
    var rgb: [Width * Height * 3] u8
    for y in Height
    {
        for x in Width
        {
            let offset = (y * Width + x) * 3
            let level  = y < Height / 2 ? 152 : 0
            rgb[offset]     = cast(u8, (level + ((19 * x + 7 * y) & 63)))
            rgb[offset + 1] = cast(u8, (level + ((3 * x + 31 * y) & 63)))
            rgb[offset + 2] = cast(u8, (level + ((10 * x + 23 * y) & 63)))
        }
    }

    let image = Image.create(Width, Height, .RGB8, rgb)
    var sizes: [2] u64
    for index in 2
    {
        let options = Webp.EncodeOptions{compression: .Lossy, quality: cast(u8, index * 100)}
        let encoded = expect image.encodeToBytes("lossy-odd.webp", options)
        Swag.require(encoded[12] == 'V' and encoded[13] == 'P' and encoded[14] == '8' and encoded[15] == ' ')
        let decoded = expect Image.decode("lossy-odd.webp", encoded.toSlice())
        Swag.require(decoded.width == Width and decoded.height == Height)
        Swag.require(decoded.pixelColor(0, 0).r < decoded.pixelColor(0, Height - 1).r)
        sizes[index] = encoded.count
    }

    Swag.require(sizes[1] > sizes[0])
    let implicit = expect image.encodeToBytes("lossless-default.webp")
    let explicit = expect image.encodeToBytes("lossless-explicit.webp", Webp.EncodeOptions{})
    Swag.require(implicit[15] == 'L' and implicit.count == explicit.count)
    for i in implicit.count
    {
        Swag.require(implicit[i] == explicit[i])
    }
}

// WebP lossy options validate format, quality and the 14-bit dimensions.
#test
{
    let image     = Image.create(1, 1, .RGB8, [11_u8, 33, 55])
    let gray      = Image.create(1, 1, .Gray8, [11_u8])
    let wide      = Image.create(16384, 1, .RGB8)
    let supported = Webp.EncodeOptions{compression: .Lossy}
    var failure: Swag.Error
    discard catch image.encodeToBytes("invalid.webp", Webp.EncodeOptions{compression: .Lossy, quality: 101}) as failure
    Swag.require(failure.value() is BadParameterError)
    discard catch image.encodeToBytes("invalid.webp", 75_u8) as failure
    Swag.require(failure.value() is BadParameterError)
    discard catch gray.encodeToBytes("invalid.webp", supported) as failure
    Swag.require(failure.value() is UnsupportedFormatError)
    discard catch wide.encodeToBytes("invalid.webp", supported) as failure
    Swag.require(failure.value() is UnsupportedFormatError)

    let encoded = expect image.encodeToBytes("lossy-single.webp", supported)
    let decoded = expect Image.decode("lossy-single.webp", encoded.toSlice())
    Swag.require(decoded.width == 1 and decoded.height == 1 and decoded.pixels.count == 4)
}

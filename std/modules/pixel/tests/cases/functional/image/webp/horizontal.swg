#global #[Swag.StrictSafety]
using Swag, Core

#test
{
    const Width  = 647
    const Height = 193
    var image = Image.create(Width, Height, .RGB8)
    let data  = image.pixels.toSlice()
    for y in Height
    {
        let row = data[y * image.rowStride until data.count]
        for x in Width
        {
            row[3 * x]     = cast(u8, ((x + (x * y / 64) % 32 + 3 * y) & 255))
            row[3 * x + 1] = cast(u8, ((3 * x + (x * y / 37) % 32 + 5 * y) & 255))
            row[3 * x + 2] = cast(u8, ((7 * x + (x * y / 79) % 32 + 7 * y) & 255))
        }
    }

    let encoded = expect image.encodeToBytes("horizontal.webp")
    Swag.require(encoded.count > 26 and (encoded[25] & 7) == 1)

    // The predictor map's only symbol is 1, coded in the short form.
    Swag.require((encoded[26] & 7) == 4)
    let decoded = expect Image.decode("horizontal.webp", encoded.toSlice())
    let rgb     = decoded.convertedTo(.RGB8)
    Swag.require(rgb.width == Width and rgb.height == Height)
    Swag.require(Slice.equals(rgb.pixels.toSlice()[0 until image.byteCount], data[0 until image.byteCount]))
}

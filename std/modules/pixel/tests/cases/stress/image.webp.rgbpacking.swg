#global #[Swag.StrictSafety]
using Swag, Core

#[Swag.TestTag("stress")]
#test
{
    const Width  = 2051
    const Height = 2951

    for format in [PixelFormat.RGB8, .RGBA8]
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
                pixel[0] = cast(u8, 15 + (x % 11) * (y % 19))
                pixel[1] = cast(u8, 21 + (x % 13) * (y % 17))
                pixel[2] = cast(u8, 33 + (x % 7) * (y % 23))
                if format == .RGBA8
                {
                    pixel[3] = cast(u8, ((37 * x + 23) & 255))
                }
            }
        }

        let bgr      = image.convertedTo(format == .RGB8 ? .BGR8 : .BGRA8)
        let rgbBytes = expect image.encodeToBytes("odd-rgb.webp")
        let bgrBytes = expect bgr.encodeToBytes("odd-bgr.webp")
        Swag.require(rgbBytes.count == bgrBytes.count and rgbBytes.count > 25)
        Swag.require((rgbBytes[25] & 7) == 1)
        Swag.require(Slice.equals(rgbBytes.toSlice(), bgrBytes.toSlice()))

        let decoded = expect Image.decode("odd-rgb.webp", rgbBytes.toSlice())
        Swag.require(decoded.width == Width and decoded.height == Height)
        let rgb = decoded.convertedTo(format)
        Swag.require(rgb.byteCount == image.byteCount)
        Swag.require(Slice.equals(rgb.pixels.toSlice()[0 until image.byteCount], data[0 until image.byteCount]))
    }
}

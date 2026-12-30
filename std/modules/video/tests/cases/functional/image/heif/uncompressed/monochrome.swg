#global #[Swag.StrictSafety]

#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    let grayPath = videoFixturePath("edited-unci-gray8-tiles.heif")
    let gray     = expect Image.load(grayPath)
    let info     = expect Image.load(grayPath, DecodeOptions{decodePixels: false})
    Swag.require(gray.width == 18 and gray.height == 10 and gray.pixelFormat == .Gray8)
    Swag.require(info.width == gray.width and
                 info.height == gray.height and
                 info.pixelFormat == .Gray8 and
                 not info.pixels.count)
    for y in gray.height
    {
        for x in gray.width
        {
            let index = cast(u64, (gray.height - y - 1) * gray.width + x)
            Swag.require(gray.pixels[index] == ((17 * x + 23 * y + 11) & 255))
        }
    }

    let wide  = expect Image.load(videoFixturePath("edited-unci-gray16.heif"))
    let pixels = wide.pixels.toSlice()
    Swag.require(wide.width == 17 and wide.height == 13 and wide.pixelFormat == .Gray16)
    for y in wide.height
    {
        for x in wide.width
        {
            let index = cast(u64, (wide.height - y - 1) * wide.width + x)
            let word = Slice.loadAt!{u16}(pixels, index * #sizeof(u16))
            Swag.require(word == ((19013 * x + 577 * y + 73) & 65535))
        }
    }
}

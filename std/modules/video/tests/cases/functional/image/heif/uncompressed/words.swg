#global #[Swag.StrictSafety]

#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    for name in ["edited-unci-rgb16.heif", "edited-unci-rgba16.heif"]
    {
        let path   = videoFixturePath(name)
        let alpha  = name == "edited-unci-rgba16.heif"
        let format = alpha ? PixelFormat.RGBA16 : PixelFormat.RGB16
        let image  = expect Image.load(path)
        let probe  = expect Image.load(path, DecodeOptions{decodePixels: false})
        Swag.require(image.width == 18 and image.height == 6 and image.pixelFormat == format)
        Swag.require(probe.pixelFormat == format and not probe.pixels.count)
        let pixels   = image.pixels.toSlice()
        let channels = alpha ? 4_u64 : 3_u64
        for y in image.height
        {
            for x in image.width
            {
                let at = cast(u64, (image.height - y - 1) * image.width + x) * channels
                Swag.require(Slice.loadAt!{u16}(pixels, (at) * #sizeof(u16)) == ((19013 * x + 577 * y + 73) & 65535))
                Swag.require(Slice.loadAt!{u16}(pixels, (at + 1) * #sizeof(u16)) == ((911 * x + 13979 * y + 11) & 65535))
                Swag.require(Slice.loadAt!{u16}(pixels, (at + 2) * #sizeof(u16)) == ((3359 * x + 3311 * y + 523) & 65535))
                if alpha
                {
                    Swag.require(Slice.loadAt!{u16}(pixels, (at + 3) * #sizeof(u16)) == ((1187 * x + 997 * y + 137) & 65535))
                }
            }
        }

        if not alpha
        {
            let thumbnail = expect Heif.loadThumbnail(path)
            var reference = image.cropped(2, 1, 10, 4)
            reference.convertTo(.RGB8)
            Swag.require(thumbnail.pixelFormat == .RGB8 and Slice.equals(reference.pixels.toSlice(), thumbnail.pixels.toSlice()))
        }
    }
}

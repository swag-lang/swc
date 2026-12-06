#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Core.Errors, Pixel

#test
{
    Heif.registerImageDecoder()
    Swag.require(Heif.matchesFileName("image.HEJ2K") and Image.canLoad("image.HEJ2K"))
    let grayPath = videoFixturePath("edited-heif-j2k-gray8.hej2k")
    let gray     = expect Image.load(grayPath)
    Swag.require(gray.width == 17 and gray.height == 13 and gray.pixelFormat == .Gray8)
    for y in gray.height
    {
        for x in gray.width
        {
            Swag.require(gray.pixelColor(x, y).r == ((13 * x + 23 * y + 1) & 255))
        }
    }

    let rgbaPath = videoFixturePath("edited-heif-j2k-rgba16.heif")
    let primary  = expect Image.load(rgbaPath)
    let probe    = expect Image.load(rgbaPath, DecodeOptions{decodePixels: false})
    Swag.require(primary.width == 13 and primary.height == 17 and primary.pixelFormat == .RGBA16)
    Swag.require(probe.width == primary.width and
                 probe.height == primary.height and
                 probe.pixelFormat == .RGBA16 and
                 not probe.pixels.count)
    let thumbnail = expect Heif.loadThumbnail(rgbaPath)
    Swag.require(thumbnail.width == 17 and thumbnail.height == 13 and thumbnail.pixelFormat == .RGBA16)
    let thumbs  = cast([*] const u16, thumbnail.pixels.storage())
    let rotated = cast([*] const u16, primary.pixels.storage())
    for y in thumbnail.height
    {
        for x in thumbnail.width
        {
            let at = cast(u64, (thumbnail.height - y - 1) * thumbnail.width + x) * 4
            let destination = cast(u64, x * primary.width + y) * 4
            Swag.require(thumbs[at] == ((19013 * x + 577 * y + 73) & 65535))
            Swag.require(thumbs[at + 1] == ((911 * x + 13979 * y + 11) & 65535))
            Swag.require(thumbs[at + 2] == ((3359 * x + 3311 * y + 523) & 65535))
            Swag.require(thumbs[at + 3] == ((1187 * x + 997 * y + 137) & 65535))
            for k in 4
            {
                Swag.require(thumbs[at + k] == rotated[destination + k])
            }
        }
    }

    var error: Swag.Error
    discard catch Image.load(rgbaPath, DecodeOptions{maxDecodedBytes: 1767}) into error
    Swag.require(error.value() is UnsupportedFormatError)
    var bytes = expect File.readAllBytes(rgbaPath)
    let ispe  = Slice.findSubslice(bytes.toSlice(), "ispe")
    Swag.require(ispe != U64.Max)
    bytes[ispe + 11] = 18
    discard catch Image.decode(rgbaPath, bytes.toSlice()) into error
    Swag.require(error.value() is InvalidFormatError)
}

#test
{
    Heif.registerImageDecoder()
    let image = expect Image.load(videoFixturePath("edited-heif-j2k-sycc420.hej2k"))
    Swag.require(image.width == 16 and image.height == 14 and image.pixelFormat == .RGB8)
    for y in image.height
    {
        for x in image.width
        {
            let luma  = cast(f32, 16 + (15 * x + 7 * y) % 224)
            let cb    = cast(f32, 90 + (11 * (x / 2) + 17 * (y / 2)) % 75 - 128)
            let cr    = cast(f32, 85 + (9 * (x / 2) + 14 * (y / 2)) % 80 - 128)
            let pixel = image.pixelColor(x, y)
            let red   = Math.clamp(cast(s32, luma + 1.402 * cr), 0, 255)
            let green = Math.clamp(cast(s32, luma - 0.344136 * cb - 0.714136 * cr), 0, 255)
            let blue  = Math.clamp(cast(s32, luma + 1.772 * cb), 0, 255)
            Swag.require(Math.abs(cast(s32, pixel.r) - red) <= 1)
            Swag.require(Math.abs(cast(s32, pixel.g) - green) <= 1)
            Swag.require(Math.abs(cast(s32, pixel.b) - blue) <= 1)
        }
    }
}

#test
{
    let path    = videoFixturePath("edited-heif-j2k-rgba16.heif")
    let preview = expect Heif.loadReducedPreview(path, 10)
    let probe   = expect Heif.loadReducedPreview(path, 10, DecodeOptions{decodePixels: false})
    Swag.require(preview.width == 7 and preview.height == 9 and preview.pixelFormat == .RGBA16)
    Swag.require(probe.width == preview.width and
                 probe.height == preview.height and
                 probe.pixelFormat == .RGBA16 and
                 not probe.pixels.count)

    // FFmpeg decoded the first reduced level as RGBA64LE before the item rotation.
    Swag.require(Hash.Crc32.compute(preview.pixels.toSlice()) == 0x88AFB650)

    var error: Swag.Error
    discard catch Heif.loadReducedPreview(path, 17) into error
    Swag.require(error.value() is UnsupportedFormatError)
    discard catch Heif.loadReducedPreview(path, 0) into error
    Swag.require(error.value() is BadParameterError)
}

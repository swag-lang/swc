#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    const Fixtures = ["edited-unci-v408.heif", "edited-unci-yuva444-tiles.heif"]
    for fixture in Fixtures
    {
        let path  = videoFixturePath(fixture)
        let image = expect Image.load(path)
        let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
        Swag.require(image.width == 34 and image.height == 22 and image.pixelFormat == .RGBA8)
        Swag.require(image.alphaMode == .Straight)
        Swag.require(probe.pixelFormat == .RGBA8 and not probe.pixels.count)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == 0x3D0AC26F_u32)
    }
}

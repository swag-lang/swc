#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    const Fixtures = [{name: "edited-unci-rgb8-alpha8.heif", width: 34, height: 22, format: PixelFormat.RGBA8, crc: 0x4D3760D0_u32},
                      {name: "edited-unci-rgb8-alpha16.heif", width: 22, height: 34, format: PixelFormat.RGBA16, crc: 0x7221676A_u32},
                      {name: "edited-unci-gray16-alpha8.heif", width: 34, height: 22, format: PixelFormat.RGBA16, crc: 0x5E2E52FB_u32}]
    for fixture in Fixtures
    {
        let path  = videoFixturePath(fixture.name)
        let image = expect Image.load(path)
        let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
        Swag.require(image.width == fixture.width and image.height == fixture.height)
        Swag.require(image.pixelFormat == fixture.format and image.alphaMode == .Straight)
        Swag.require(probe.pixelFormat == fixture.format and not probe.pixels.count)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == fixture.crc)
    }
}

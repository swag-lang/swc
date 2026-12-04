#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    const Fixtures = [{name: "edited-unci-gray-alpha8.heif", format: PixelFormat.RGBA8, crc: 0x78399FE0_u32},
                      {name: "edited-unci-gray-alpha16.heif", format: PixelFormat.RGBA16, crc: 0xB91EDDD0_u32}]
    for fixture in Fixtures
    {
        let path  = videoFixturePath(fixture.name)
        let image = expect Image.load(path)
        let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
        Swag.require(image.width == 34 and image.height == 22 and image.alphaMode == .Straight)
        Swag.require(image.pixelFormat == fixture.format and
                     probe.pixelFormat == fixture.format and
                     not probe.pixels.count)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == fixture.crc)
    }
}

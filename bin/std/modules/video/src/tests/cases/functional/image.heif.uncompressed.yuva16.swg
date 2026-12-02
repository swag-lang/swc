#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    const Fixtures = [{name: "edited-unci-yuva16-packed.heif", crc: 0x95B7AD5E_u32},
                      {name: "edited-unci-yuva16-tiled.heif", crc: 0x3F6E2AAC_u32}]
    for fixture in Fixtures
    {
        let path  = videoFixturePath(fixture.name)
        let image = expect Image.load(path)
        let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
        Swag.require(image.width == 34 and image.height == 22 and image.alphaMode == .Straight)
        Swag.require(image.pixelFormat == .RGBA16 and probe.pixelFormat == .RGBA16 and not probe.pixels.count)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == fixture.crc)
    }
}

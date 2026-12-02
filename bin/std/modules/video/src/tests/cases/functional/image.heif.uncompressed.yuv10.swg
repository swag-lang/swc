#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()
    const Fixtures = [{name: "edited-unci-y210.heif", crc: 0xE0ECC7B8_u32},
                      {name: "edited-unci-v210.heif", crc: 0xEC3D6B68_u32},
                      {name: "edited-unci-v410.heif", crc: 0x7B403047_u32}]
    for fixture in Fixtures
    {
        let path  = videoFixturePath(fixture.name)
        let image = expect Image.load(path)
        let probe = expect Image.load(path, DecodeOptions{decodePixels: false})
        Swag.require(image.width == 34 and image.height == 22 and image.pixelFormat == .RGB16)
        Swag.require(probe.pixelFormat == .RGB16 and not probe.pixels.count)
        Swag.require(Hash.Crc32.compute(image.pixels.toSlice()) == fixture.crc)
    }
}

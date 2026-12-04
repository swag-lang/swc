#global if #command == Swag.CompilerCommand.Test
#global private

using Swag, Core, Pixel

#test
{
    Heif.registerImageDecoder()

    // Subsampled cases use centered bilinear reconstruction. The 4:4:4 case uses studio BT.709.
    const Fixtures = [{name: "edited-unci-yuv16-420.heif", crc: 0xFC231EA2_u32},
                      {name: "edited-unci-yuv16-422.heif", crc: 0xFC85C0B7_u32},
                      {name: "edited-unci-yuv16-444.heif", crc: 0x04BF361F_u32}]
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

#global #[Swag.StrictSafety]

#global private

using Core, Pixel

// Display P3 that only the code points of the container declare shows its sRGB values, and stays as stored otherwise.
#test
{
    const Patches: [8] u32 = [0x000000, 0xFFFFFF, 0xC83C28, 0x28B446, 0x323CC8, 0x808080, 0xFADC1E, 0x6432C8]
    const Shown:   [8] u32 = [0x000000, 0xFFFFFF, 0xD92A17, 0x00B731, 0x2F3CD0, 0x808080, 0xFFDB00, 0x6C2FD0]

    func check(image: *const Image, expected: [..] const u32)
    {
        for color, index in expected
        {
            let pixel = image.pixelColor(cast(s32, index) * 16 + 8, 8)
            Swag.require(Math.abs(pixel.r - cast(s32, color >> 16)) <= 2 and
                         Math.abs(pixel.g - cast(s32, color >> 8 & 0xFF)) <= 2 and
                         Math.abs(pixel.b - cast(s32, color & 0xFF)) <= 2,
                         Format.toString("patch %: %", index, pixel).toString())
        }
    }

    Video.Heif.registerImageDecoder()
    Video.Avif.registerImageDecoder()
    for name in ["generated-heic-p3-nclx.heic", "generated-avif-p3-nclx.avif"]
    {
        let path   = videoFixturePath(name)
        let stored = expect Image.load(path)
        check(ref stored, Patches)
        Swag.require(not stored.hasDisplayColors() and stored.metadata[0].isTag("cICP"))
        Swag.require(Slice.equals(stored.metadata[0].value.toSlice(), [12_u8, 13, 0, 1]))
        let shown = expect Image.load(path, {useDisplayColors: true})
        check(ref shown, Shown)
        Swag.require(shown.hasDisplayColors())
    }
}

#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

func rgbMatrixProfile()->[280] u8
{
    const Colorants:  [3][3] u32 = [[39961, 20390, 1276], [13451, 41003, 3989], [9778, 4143, 48800]]
    const MatrixTags: [3] u32    = [0x7258595A, 0x6758595A, 0x6258595A]
    const GammaTags:  [3] u32    = [0x72545243, 0x67545243, 0x62545243]
    var bytes: [280] u8
    putBigEndianWord(bytes.buffer, 0, bytes.count)
    bytes[8] = 2
    putBigEndianWord(bytes.buffer, 16, 0x52474220)     // RGB
    putBigEndianWord(bytes.buffer, 20, 0x58595A20)     // XYZ
    putBigEndianWord(bytes.buffer, 36, 0x61637370)     // acsp
    putBigEndianWord(bytes.buffer, 128, 6)
    for component in 3_u32
    {
        let entry   = 132 + component * 12
        let payload = 204 + component * 20
        putBigEndianWord(bytes.buffer, entry, MatrixTags[component])
        putBigEndianWord(bytes.buffer, entry + 4, payload)
        putBigEndianWord(bytes.buffer, entry + 8, 20)
        putBigEndianWord(bytes.buffer, payload, 0x58595A20)
        for channel in 3_u32
        {
            putBigEndianWord(bytes.buffer, payload + 8 + channel * 4, Colorants[component][channel])
        }

        putBigEndianWord(bytes.buffer, entry + 36, GammaTags[component])
        putBigEndianWord(bytes.buffer, entry + 40, 264)
        putBigEndianWord(bytes.buffer, entry + 44, 14)
    }

    putBigEndianWord(bytes.buffer, 264, 0x63757276)     // curv
    putBigEndianWord(bytes.buffer, 272, 1)
    bytes[276] = 2
    bytes[277] = 51
    return bytes
}

// RGB matrix and tone curves convert to sRGB while preserving unrelated metadata.
#test
{
    const Input:    [18] u8 = [0, 0, 0, 255, 255, 255, 194, 143, 133, 36, 82, 211, 0, 255, 0, 128, 128, 128]
    const Expected: [18] u8 = [0, 0, 0, 255, 255, 255, 211, 144, 134, 0, 81, 216, 0, 255, 0, 129, 129, 129]
    let profile = rgbMatrixProfile()
    var image   = Image.create(6, 1, .RGB8)
    Slice.copy(image.pixels.toSlice()[0 until Input.count], Input)
    var icc: ImageMetadata
    icc.tag = "ICC"
    icc.value.add(profile)
    image.metadata.add(#move icc)
    var note: ImageMetadata
    note.tag = "Comment"
    note.value.add("kept")
    image.metadata.add(#move note)

    expect image.convertIccToSrgb()
    for index in Input.count
    {
        Swag.require(Math.abs(cast(s32, image.pixels[index]) - Expected[index]) <= 1)
    }

    Swag.require(image.metadata.count == 1 and image.metadata[0].isTag("Comment"))
    Swag.require(Slice.equals(image.metadata[0].value.toSlice(), "kept"))
}

// A profile with the wrong color space fails without mutating pixel bytes or metadata.
#test
{
    let profile = rgbMatrixProfile()
    var image   = Image.create(1, 1, .Gray8, [128_u8])
    var icc: ImageMetadata
    icc.tag = "ICC"
    icc.value.add(profile)
    image.metadata.add(#move icc)
    const Original: [1] u8 = [128]

    requireError(try image.convertIccToSrgb(), UnsupportedFormatError)
    Swag.require(image.pixels[0] == Original[0] and image.metadata.count == 1)
}

// Requires a row of patches as wide as `side`, within one step of Little CMS.
func requirePatches(image: *const Image, side: s32, expected: [..] const u32)
{
    for color, index in expected
    {
        let pixel = image.pixelColor(cast(s32, index) * side + side / 2, side / 2)
        Swag.require(Math.abs(pixel.r - cast(s32, color >> 16)) <= 1 and
                     Math.abs(pixel.g - cast(s32, color >> 8 & 0xFF)) <= 1 and
                     Math.abs(pixel.b - cast(s32, color & 0xFF)) <= 1,
                     Format.toString("patch %: %", index, pixel).toString())
    }
}

// Sampled and parametric curves, lookup tables and gray profiles of any white point convert like Little CMS.
#test
{
    func check(name: string, expected: [..] const u32)
    {
        var image = expect Image.load(getTestFixturePath(name))
        Swag.require(image.metadata.count == 1 and image.metadata[0].isTag("ICC"))
        expect image.convertIccToSrgb()
        Swag.require(image.metadata.isEmpty())
        requirePatches(ref image, 1, expected)
    }

    check("icc-rgb-sampled.tif", [0x000000, 0xFFFFFF, 0xD92A17, 0x00B731, 0x1833D0, 0x808080, 0xFFDB00, 0x0A0C09])
    check("icc-rgb-param.tif", [0x000000, 0xFFFFFF, 0xD92A17, 0x00B731, 0x1733D0, 0x808080, 0xFFDB00, 0x0A0C09])
    check("icc-rgb-param4.tif", [0x191919, 0xFCFCFC, 0xDD483A, 0x00BE4E, 0x384BD5, 0x8E8E8E, 0xFDDD00, 0x282B27])
    check("icc-rgb-lut.tif", [0x000000, 0xFFF8FF, 0x964444, 0x328768, 0x003A67, 0x777374, 0xF3C780, 0x090909])
    check("icc-rgb-stages.tif", [0x0E0011, 0xFFFFFF, 0xC02C1B, 0x00AA2E, 0x1C28CC, 0x71787A, 0xE6DA00, 0x120315])
    check("icc-gray.tif", [0x000000, 0xFFFFFF, 0x2B2B2B, 0x4F4F4F, 0x797979, 0x949494, 0xC2C2C2, 0xE3E3E3])
    check("icc-graylab.tif", [0x000000, 0xFFFFFF, 0x171717, 0x2B2B2B, 0x4D4D4D, 0x676767, 0xA0A0A0, 0xD1D1D1])
}

// The decoders of CMYK pictures apply the profile of the inks, and keep it apart from the RGB pixels.
#test
{
    const FirstPress:  [8] u32 = [0xF9F9F9, 0x00B0ED, 0xE3448D, 0xFBE32D, 0x222222, 0x867AB6, 0xC4AB61, 0xC5B7B0]
    const SecondPress: [8] u32 = [0xF9F9F9, 0x00B1EE, 0xE3438D, 0xFBE32D, 0x232323, 0x857AB6, 0xC4AB61, 0xC5B7B0]
    for name in ["icc-cmyk.jpg", "icc-cmyk-jpeg.tif", "icc-cmyk.tif"]
    {
        let bytes = expect File.readAllBytes(getTestFixturePath(name))
        var image = expect Image.decode(name, bytes.toSlice())
        requirePatches(ref image, 8, name == "icc-cmyk.tif" ? cast([..] const u32, SecondPress) : cast([..] const u32, FirstPress))
        let profile = image.metadata.backPtr()
        Swag.require(profile.isTag("ICC.CMYK") and profile.value.count == (name == "icc-cmyk.tif" ? 1004_u64 : 2400))
        requireError(try image.convertIccToSrgb(), InvalidFormatError)

        // The colors do not depend on the wish for the records.
        let bare = expect Image.decode(name, bytes.toSlice(), {decodeMetadata: false})
        Swag.require(bare.metadata.isEmpty() and Slice.equals(bare.pixels.toSlice(), image.pixels.toSlice()))
    }
}

// Damaged profiles fail without touching the image, or leave the inks to filter the light evenly.
#test
{
    for name in ["icc-rgb-sampled.tif", "icc-rgb-param4.tif", "icc-rgb-lut.tif", "icc-rgb-stages.tif", "icc-gray.tif"]
    {
        let source = expect Image.load(getTestFixturePath(name))
        let count  = source.metadata[0].value.count
        for step in 400_u64
        {
            // One changed byte of the header, the tag table or the tags, or a shorter profile.
            var image   = source
            let profile = ref image.metadata[0].value
            let at      = (step * 7919 + 17) % count
            if step % 5
            {
                profile[at] = cast(u8, (step * 37) & 0xFF)
            }
            else
            {
                profile.resize(at)
            }

            let before = profile.count
            catch { try image.convertIccToSrgb() }
            {
                Swag.require(image.metadata[0].value.count == before and Slice.equals(image.pixels.toSlice(), source.pixels.toSlice()))
            }
        }
    }

    // A profile that loses its transform still leaves a picture.
    var bytes = expect File.readAllBytes(getTestFixturePath("icc-cmyk.jpg"))
    let tag   = Utf8.indexOf(bytes.toSlice(), "mft1")
    bytes[tag] = 'x'
    let plain = expect Image.decode("damaged.jpg", bytes.toSlice())
    let cyan  = plain.pixelColor(12, 4)
    Swag.require(cyan.r < 4 and cyan.g > 250 and cyan.b > 250 and plain.metadata.backPtr().isTag("ICC.CMYK"))
}

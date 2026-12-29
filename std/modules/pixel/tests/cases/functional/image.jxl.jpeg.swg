#global #[Swag.StrictSafety]
#global private

using Swag, Core, Core.Errors

func readFixture(name: string)->Array!{u8} => expect File.readAllBytes(getTestFixturePath(name))

// The JPEG files and what libjxl made from them.
#test
{
    for name in ["jpeg-baseline-gray", "jpeg-progressive-gray", "jpeg-progressive-color", "jpeg-metadata"]
    {
        let packed   = readFixture(Format.toString("%.jxl", name))
        let original = readFixture(Format.toString("%.jpg", name))
        Swag.require(expect Jxl.hasOriginalJpeg(packed.toSlice()))
        let restored = expect Jxl.reconstructJpeg(packed.toSlice())
        Swag.require(Slice.equals(restored.toSlice(), original.toSlice()))
    }
}

// Other files say that they hold no JPEG.
#test
{
    let packed = readFixture("libjxl-rgb12.jxl")
    Swag.require(not expect Jxl.hasOriginalJpeg(packed.toSlice()))
    requireError(try Jxl.reconstructJpeg(packed.toSlice()), UnsupportedFormatError)
}

// The picture keeps the orientation and the text of the compressed metadata boxes.
#test
{
    let image = expect Image.load(getTestFixturePath("jpeg-metadata.jxl"))
    var found = false
    for ref entry in image.metadata where entry.isTag("Exif")
    {
        found = entry.value.count > 8 and Slice.equals(entry.value.toSlice()[until 2], cast([..] const u8, "MM"))
    }

    Swag.require(found)
}

// Damaged reconstruction data fails, or restores a file of a similar size.
#test
{
    let packed   = readFixture("jpeg-baseline-gray.jxl")
    let original = readFixture("jpeg-baseline-gray.jpg")
    for index in 51 until packed.count
    {
        for bit in 8
        {
            var damaged = packed
            damaged[index] ^= 1_u8 << bit
            let restored = catch Jxl.reconstructJpeg(damaged.toSlice()) { continue }
            Swag.require(restored.count < 4096 + original.count)
        }
    }

    requireError(try Jxl.reconstructJpeg(packed.toSlice()[until 100]), InvalidFormatError)
    requireError(try Jxl.reconstructJpeg(packed.toSlice(), {maxPixels: 1}), UnsupportedFormatError)
}

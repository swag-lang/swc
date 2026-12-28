#global internal

using Core

func keyOutTestPairs()->[6] struct { ground, foreground: Color }
{
    return [
        {Color.fromRgb(17, 83, 149), Color.fromRgb(210, 160, 35)},
        {Color.fromRgb(40, 100, 151), Color.fromRgb(41, 101, 160)},
        {Color.fromRgb(255, 255, 255), Color.fromRgb(0, 0, 0)},
        {Color.fromRgb(219, 31, 135), Color.fromRgb(0, 255, 28)},
        {Color.fromRgb(0, 137, 199), Color.fromRgb(251, 137, 199)},
        {Color.fromArgb(13, 233, 16, 94), Color.fromArgb(212, 233, 16, 94)},
    ]
}

func keyOutTestImage(format: PixelFormat, width, height: s32)->Image
{
    var image = Image.create(width, height, format)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "key", signature: 23})
    let bytes = image.pixels.toSlice()
    var seed = 0x7ACE2371_u32
    for i in image.byteCount / 4
    {
        Slice.storeAt(bytes, i * 4, nextRandom(ref seed))
    }
    return image
}

func assertKeyOutImage(actual, reference: *const Image)
{
    Swag.require(actual.width == reference.width and actual.height == reference.height)
    Swag.require(actual.pixelFormat == reference.pixelFormat and actual.alphaMode == reference.alphaMode)
    Swag.require(actual.colorEncoding == reference.colorEncoding and actual.metadata[0].signature == 23)
    Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
}

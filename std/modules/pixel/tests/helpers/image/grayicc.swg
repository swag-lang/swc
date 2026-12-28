using Core

func grayIccInput(name: string, width, height: s32, format: PixelFormat)->Image
{
    let fixture = expect Image.load(getTestFixturePath(name))
    var image = Image.create(width, height, format)
    image.metadata = fixture.metadata
    var marker = ImageMetadata{tag: "Gray fixture", signature: 37}
    marker.value.add([31_u8, 217, 115])
    image.metadata.add(#move marker)

    let bytes = format.bitDepth() / 8
    for i in image.pixels.count / bytes
    {
        if bytes == 1
        {
            image.pixels[i] = cast #wrap(u8, 151 * i + 37)
        }
        else
        {
            Slice.storeAt(image.pixels.toSlice(), i * bytes, cast #wrap(u16, 31393 * i + 5717))
        }
    }

    return image
}

func assertGrayIccResult(result, native: *const Image)
{
    Swag.require(result.width == native.width and result.height == native.height)
    Swag.require(result.pixelFormat == native.pixelFormat and result.colorEncoding == native.colorEncoding)
    Swag.require(Slice.equals(result.pixels.toSlice(), native.pixels.toSlice()))
    Swag.require(result.metadata.count == native.metadata.count)
    for record, i in result.metadata
    {
        let expected = ref native.metadata[i]
        Swag.require(record.tag == expected.tag and record.signature == expected.signature)
        Swag.require(Slice.equals(record.value.toSlice(), expected.value.toSlice()))
    }
}

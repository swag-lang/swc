#global internal

using Core

const ExpandTestMargins: [8] struct { left, top, right, bottom: s32 } =
[
    {1, 2, 3, 4},
    {-2, -1, 3, 2},
    {-3, 2, 0, -1},
    {2, -2, -3, -2},
    {-18, 0, 20, 0},
    {0, 10, 0, -9},
    {Swag.S32.Min, 0, Swag.S32.Max, 0},
    {0, 0, 0, 0},
]

func expandTestImage(format: PixelFormat, mode: AlphaMode, width, height: s32)->Image
{
    var image = Image.create(width, height, format, alphaMode: mode)
    image.setColorEncoding(format.isFloat() ? .Linear : .Srgb)
    var record = ImageMetadata{tag: "margins", signature: 23}
    record.value.add([7_u8, 24, 39])
    image.metadata.add(#move record)
    for i in image.byteCount
    {
        image.pixels[i] = cast #wrap(u8, 149 * i + 37)
    }
    return image
}

func assertExpandedStorage(actual, reference: *const Image)
{
    Swag.require(actual.width == reference.width and actual.height == reference.height)
    Swag.require(actual.isValid())
    Swag.require(actual.rowStride == reference.rowStride and actual.pixelFormat == reference.pixelFormat)
    Swag.require(actual.alphaMode == reference.alphaMode and actual.colorEncoding == reference.colorEncoding)
    Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
}

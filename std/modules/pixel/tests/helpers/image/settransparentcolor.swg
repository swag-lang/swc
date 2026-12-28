#global internal

using Core

func transparentColorTestImage(format: PixelFormat, mode: AlphaMode, width, height: s32)->Image
{
    var image = Image.create(width, height, format, alphaMode: mode)
    image.setColorEncoding(.Srgb)
    var record = ImageMetadata{tag: "transparent color", signature: 13}
    record.value.add([7_u8, 24, 39])
    image.metadata.add(#move record)
    let bytes = image.pixels.toSlice()
    var seed = 0x7ACE2371_u32
    for i in image.byteCount / 4
    {
        Slice.storeAt(bytes, 4 * i, nextRandom(ref seed))
        let alpha: [4] u8 = [0, 1, 128, 255]
        bytes[4 * i + 3] = alpha[i % 4]
    }
    return image
}

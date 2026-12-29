#global #[Swag.StrictSafety]
#global internal

using Core

const ByteKernelTestKernels = [Image.Kernel.GaussianBlur3x3Light, .GaussianBlur3x3Strong, .GaussianBlur5x5,
                               .BoxBlur3x3, .BoxBlur5x5, .Sharpen3x3Strong, .Sharpen3x3Cross, .Soften3x3,
                               .EmbossLeft3x3Light, .EmbossLeft3x3Medium, .EmbossLeft3x3Strong,
                               .EmbossRight3x3Light, .EmbossRight3x3Medium, .EmbossRight3x3Strong,
                               .Laplacian8, .DiagonalGradient, .HorizontalGradient, .HorizontalLine,
                               .Laplacian8Strong, .Laplacian4, .SobelHorizontal3x3, .SobelVertical3x3,
                               .PrewittHorizontal3x3, .PrewittVertical3x3]

func byteKernelTestImage(format: PixelFormat, width, height: s32)->Image
{
    var image = Image.create(width, height, format)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "kernel", signature: 7})
    var seed = 0x7A21D93B_u32
    let bytes = image.pixels.toSlice()
    let hasAlpha = format.hasAlpha()
    for i in image.byteCount / 4
    {
        let word = nextRandom(ref seed)
        Slice.storeAt(bytes, i * 4, word)
        if not hasAlpha
        {
            continue
        }
        if i % 7 == 0
        {
            bytes[i * 4 + 3] = 0
        }
        else if i % 7 == 1
        {
            bytes[i * 4 + 3] = 255
        }
        else if i % 7 == 2
        {
            bytes[i * 4 + 3] = 1
        }
    }

    for at in (image.byteCount & ~3_u64) until image.byteCount
    {
        bytes[at] = cast #wrap(u8, nextRandom(ref seed))
    }
    return image
}

func assertByteKernelParity(actual, reference, source: *const Image, kernel: Image.Kernel)
{
    Swag.require(actual.width == source.width and actual.height == source.height)
    Swag.require(actual.pixelFormat == source.pixelFormat and actual.alphaMode == source.alphaMode)
    Swag.require(actual.colorEncoding == source.colorEncoding)
    if not source.pixelFormat.hasAlpha()
    {
        Swag.require(Slice.equals(actual.pixels.toSlice(), reference.pixels.toSlice()))
        return
    }

    let tolerance = kernelFiltersAlpha(cast([..] const s32, kernel)) ? 1_s32 : 0_s32
    for value, at in actual.pixels.toSlice()
    {
        if at % 4 == 3
        {
            Swag.require(value == source.pixels[at])
        }
        else
        {
            Swag.require(Math.abs(cast(s32, value) - cast(s32, reference.pixels[at])) <= tolerance)
        }
    }
}

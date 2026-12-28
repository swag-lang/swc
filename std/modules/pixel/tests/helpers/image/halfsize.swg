#global internal

using Core

func byteHalfTestImage(format: PixelFormat, mode: AlphaMode, width, height: s32)->Image
{
    var image = Image.create(width, height, format, alphaMode: mode)
    image.setColorEncoding(.Srgb)
    image.metadata.add({tag: "half-size", signature: 37})
    let bytes = image.pixels.toSlice()
    var seed = 0x7ACE2371_u32
    for i in image.byteCount / 4
    {
        Slice.storeAt(bytes, 4 * i, nextRandom(ref seed))
    }
    return image
}

func assertByteHalfImage(actual, reference, input: *const Image)
{
    Swag.require(actual.width == input.width / 2 and actual.height == input.height / 2)
    Swag.require(actual.pixelFormat == input.pixelFormat and actual.alphaMode == input.alphaMode)
    Swag.require(actual.colorEncoding == input.colorEncoding)
    let tolerance = input.alphaMode == .Straight ? 1_s32 : 0_s32
    let rowStride = cast(u64, input.rowStride)
    for i in actual.byteCount / 4
    {
        let destinationWidth = cast(u64, actual.width)
        let first = 2 * (i / destinationWidth) * rowStride + (i % destinationWidth) * 8
        let next  = first + rowStride
        let alphaSum = cast(u32, input.pixels[first + 3]) + input.pixels[first + 7] +
                       input.pixels[next + 3] + input.pixels[next + 7]
        let at = i * 4
        for lane in 4_u64
        {
            let native = reference.pixels[at + lane]
            let gpu    = actual.pixels[at + lane]
            let delta  = Math.abs(cast(s32, gpu) - cast(s32, native))
            Swag.require(delta <= tolerance)
            if lane == 3 and alphaSum % 4 != 2
            {
                Swag.require(delta == 0)
            }
        }
    }
}

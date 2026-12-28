#global internal

using Core

const HalfEncodingFormats = [PixelFormat.GrayF16, .GrayAlphaF16, .RGBF16, .RGBAF16]

// Every binary16 code occurs in every channel, including signed zeros,
// subnormals and both signs of signaling and quiet NaNs. Stagger the channels
// to detect an RGB lane mix-up, and end with a partial word for Gray and RGB.
func halfEncodingInput(format: PixelFormat, target: ColorEncoding, size: s32 = 257)->Image
{
    var image = Image.create(size, size, format)
    image.setColorEncoding(target == .Linear ? .Srgb : .Linear)
    image.metadata.add({signature: 31_u32})
    let bytes    = image.pixels.toSlice()
    let channels = cast(u64, format.channels())
    for i in cast(u64, size) * cast(u64, size)
    {
        for channel in channels
        {
            Slice.storeAt(bytes, (i * channels + channel) * 2, cast #wrap (u16, i + channel * 17389))
        }
    }

    return image
}

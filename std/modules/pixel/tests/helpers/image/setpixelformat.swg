#global internal

using Core

const ByteConversionTestFormats = [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8, .Gray8, .GrayAlpha8]

func byteConversionTestPair(source, target: PixelFormat, mode: AlphaMode)->bool
{
    return mode == .Straight or (source.hasAlpha() and (source.isGrayscale() or not target.isGrayscale()))
}

func grayTieStressImage(format: PixelFormat)->Image
{
    let blueFirst = format == .BGR8 or format == .BGRA8
    var colors: Array!{u8}
    for red in 256_s32
    {
        for green in 256_s32
        {
            // Include the exact half-byte triples and the neighbors on both sides.
            let blue = ((7500 - (1063 * red + 3576 * green) % 5000) * 3241) % 5000
            if blue >= 256
            {
                continue
            }
            for b in Math.max(0, blue - 1) to Math.min(255, blue + 1)
            {
                let first = cast(u8, blueFirst ? b : red)
                let third = cast(u8, blueFirst ? red : b)
                colors.add([first, cast(u8, green), third])
                if format.hasAlpha()
                {
                    colors.add(cast(u8, (red + b + green) & 255))
                }
            }
        }
    }

    let width = cast(s32, colors.count / (format.bitsPerPixel() / 8))
    var image = Image.create(width, 1, format, colors.toSlice())
    image.setColorEncoding(.Srgb)
    var record = ImageMetadata{tag: "luma ties", signature: 23}
    record.value.add([7_u8, 24, 39])
    image.metadata.add(#move record)
    return image
}

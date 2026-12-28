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

const WideConversionFormats = [PixelFormat.RGB16, .RGBA16, .Gray16, .GrayAlpha16, .RGB8, .BGR8,
                               .RGBA8, .BGRA8, .Gray8, .GrayAlpha8]

func wideConversionPair(source, target: PixelFormat)->bool
{
    return (source.bitDepth() == 16 or target.bitDepth() == 16) and (source.isGrayscale() or not target.isGrayscale())
}

func wideConversionInput(format: PixelFormat)->Image
{
    var image = Image.create(17, 7, format)
    image.setColorEncoding(.Srgb)
    const Levels = [0_u16, 1, 128, 129, 256, 257, 1024, 16383, 16384, 32767, 32768, 0xDEAD, 65534, 65535]
    if format.bitDepth() == 16
    {
        for i in image.pixels.count / 2
        {
            Slice.storeAt(image.pixels.toSlice(), i * 2, Levels[(13 * i + i / Levels.count) % Levels.count])
        }
    }
    else
    {
        for i in image.pixels.count
        {
            image.pixels[i] = cast #wrap(u8, 151 * i + 37)
        }
    }
    var record = ImageMetadata{tag: "wide conversion", signature: 37}
    record.value.add([13_u8, 41, 79])
    image.metadata.add(#move record)
    return image
}

func verifyWideGrayConversion(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    let strict = supportsWeightedResizeFloat(device)
    for source in [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8, .RGB16, .RGBA16]
    {
        var input = source.bitDepth() == 16 ?
                    Image.create(257, 257, source) : grayTieStressImage(source)
        if source.bitDepth() == 16
        {
            input.setColorEncoding(.Srgb)
            input.metadata.add({tag: "wide luminance", signature: 37})
            let target = input.pixels.toSlice()
            let step = input.bytesPerPixel
            for i in target.count / step
            {
                let red = cast #wrap(u32, i * 6151) & 0xFFFF
                let green = cast #wrap(u32, i * 5917 + i / 17) & 0xFFFF
                let exact = ((7500 - (1063 * red + 3576 * green) % 5000) * 3241) % 5000
                let near = exact + 5000 * (cast(u32, i) % 12)
                let blue = near + cast(u32, i % 3) - (near != 0 ? 1_u32 : 0_u32)
                let at = i * step
                Slice.storeAt(target, at, cast(u16, red))
                Slice.storeAt(target, at + 2, cast(u16, green))
                Slice.storeAt(target, at + 4, cast(u16, blue))
                if source.hasAlpha()
                {
                    Slice.storeAt(target, at + 6, cast #wrap(u16, i))
                }
            }
        }

        for format in [PixelFormat.Gray8, .GrayAlpha8, .Gray16, .GrayAlpha16] where source.bitDepth() == 16 or format.bitDepth() == 16
        {
            let native = input.convertedTo(format)
            if not strict
            {
                var error: Swag.Error
                discard catch input.convertedIntegerFormatGpu(format, device) into error
                Swag.require(error.value() is ImageProcessingError)
                continue
            }

            if let adapter = hardware
            {
                let actual = try input.convertedTo(format, .Gpu, adapter)
                Swag.require(actual.placement == .Gpu)
                assertRearrangedImage(ref actual.image, ref native)
            }
            else
            {
                let actual = try input.convertedIntegerFormatGpu(format, device)
                assertRearrangedImage(ref actual, ref native)
            }
        }
    }
}

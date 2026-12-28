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

func verifyPackedTransparentColor(device: Gpu.IDevice, hardware: maybe *Gpu.VulkanDevice = null) fail
{
    const Formats = [PixelFormat.GrayAlpha8, .GrayAlpha16, .RGBA16, .RGBAF16, .RGBAF32]
    const FloatCodes = [0_u32, 0x80000000, 1, 0x80000001, 0x3F800000, 0x7F800000, 0xFF800000, 0x7FC00001, 0xFF800001]
    let color = Color.fromArgb(19, 231, 7, 149)
    var gray = Image.create(257, 257, .GrayAlpha8, alphaMode: .Premultiplied)
    gray.metadata.add({signature: 37})
    for i in gray.pixels.count / 2
    {
        gray.pixels[i * 2] = cast #wrap(u8, i)
        gray.pixels[i * 2 + 1] = cast #wrap(u8, i / 256)
    }
    var expectedGray = gray
    expectedGray.setTransparentColor(color)
    if let adapter = hardware
    {
        Swag.require((try gray.setTransparentColor(color, .Gpu, adapter)) == .Gpu)
    }
    else
    {
        try gray.setTransparentColorGpu(color, device)
    }
    assertRearrangedImage(ref gray, ref expectedGray)
    for format in Formats
    {
        let bits = format.bitDepth()
        let dimension = bits == 16 ? 257 : 17
        let channels = cast(u32, format.channels())
        for encoding in [ColorEncoding.Srgb, .Linear] where encoding != .Linear or format.isFloat()
        {
            var input = Image.create(dimension, dimension, format)
            input.setColorEncoding(encoding)
            input.metadata.add({tag: "packed transparency", signature: 37})
            let data = input.pixels.toSlice()
            for i in cast(u32, input.width * input.height)
            {
                for channel in channels
                {
                    let at = i * channels + channel
                    let alpha = channel == channels - 1
                    let clear = alpha and i % 4 < 2
                    if bits == 8
                    {
                        data[at] = clear ? 0_u8 : cast #wrap(u8, 151 * i + 71 * channel)
                    }
                    else if bits == 16
                    {
                        let zero = format.isFloat() and i % 4 == 1 ? 0x8000_u16 : 0_u16
                        let code = clear ? zero : cast #wrap(u16, 151 * i + 2671 * channel)
                        Slice.storeAt(data, at * 2, code)
                    }
                    else
                    {
                        let code = clear ? ((i % 4) << 31) : FloatCodes[(i + 17 * channel) % FloatCodes.count]
                        Slice.storeAt(data, at * 4, code)
                    }
                }
            }

            var expected = input
            expected.setTransparentColor(color)
            var actual = input
            let address = cast(u64, actual.pixels.buffer)
            if let adapter = hardware
            {
                Swag.require((try actual.setTransparentColor(color, .Gpu, adapter)) == .Gpu)
            }
            else
            {
                try actual.setTransparentColorGpu(color, device)
            }
            Swag.require(cast(u64, actual.pixels.buffer) == address and actual.metadata[0].signature == 37)
            assertRearrangedImage(ref actual, ref expected)
        }
    }
}

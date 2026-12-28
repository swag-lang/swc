using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for source in ByteConversionTestFormats
    {
        for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or source.hasAlpha()
        {
            for size in [[1, 1], [3, 1], [7, 9], [17, 19]]
            {
                let input = expandTestImage(source, mode, size[0], size[1])
                for target in ByteConversionTestFormats where byteConversionTestPair(source, target, mode)
                {
                    let reference = input.convertedTo(target)
                    let actual = expect input.convertedByteFormatGpu(target, device)
                    assertRearrangedImage(ref actual, ref reference)
                }
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    for format in [PixelFormat.RGB8, .BGR8, .RGBA8, .BGRA8]
    {
        let input = grayTieStressImage(format)
        for gray in [PixelFormat.Gray8, .GrayAlpha8]
        {
            let reference = input.convertedTo(gray)
            let actual = expect input.convertedByteFormatGpu(gray, device)
            assertRearrangedImage(ref actual, ref reference)
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    var input = expandTestImage(.BGRA8, .Premultiplied, 256, 256)
    for i in 65536_u64
    {
        let at     = 4 * i
        let sample = cast #wrap(u8, i)
        input.pixels[at]     = sample
        input.pixels[at + 1] = 255 - sample
        input.pixels[at + 2] = sample ^ 0x7E
        input.pixels[at + 3] = cast(u8, i >> 8)
    }

    let reference = input.convertedTo(.RGB8)
    let actual = expect input.convertedByteFormatGpu(.RGB8, device)
    assertRearrangedImage(ref actual, ref reference)

    var gray = expandTestImage(.GrayAlpha8, .Premultiplied, 256, 256)
    for i in 65536_u64
    {
        gray.pixels[i * 2]     = cast #wrap(u8, i)
        gray.pixels[i * 2 + 1] = cast(u8, i >> 8)
    }
    for target in [PixelFormat.Gray8, .RGB8, .RGBA8, .BGRA8]
    {
        let grayReference = gray.convertedTo(target)
        let grayActual = expect gray.convertedByteFormatGpu(target, device)
        assertRearrangedImage(ref grayActual, ref grayReference)
    }
}

#test
{
    let input = expandTestImage(.RGBA8, .Premultiplied, 17, 9)
    let reference = input.convertedTo(.GrayAlpha8)
    let copied = expect input.convertedSamplesTo(.GrayAlpha8, .Auto)
    Swag.require(copied.placement == .Cpu)
    assertRearrangedImage(ref copied.image, ref reference)

    var unchanged = input
    var error: Swag.Error
    discard catch unchanged.convertTo(.GrayAlpha8, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref unchanged, ref input)

    error = {}
    discard catch unchanged.convertTo(.RGBAF32, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref unchanged, ref input)
}

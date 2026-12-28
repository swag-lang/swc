#global private

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let submissions = device.stats().submissions
    expect verifyGrayscaleIdentity(device)
    Swag.require(device.stats().submissions == submissions)
    Swag.require(supportsGrayscaleFloat32(device))
    expect verifyWideGrayscaleDevice(device)
}

#test
{
    for format in [PixelFormat.RGB16, .RGBA16]
    {
        let input = wideGrayscaleInput(format, 19, 5)
        var reference = input
        reference.grayscale(0.37)
        for placement in [Swag.ComputePlacement.Cpu, .Auto]
        {
            var actual = input
            Swag.require((expect actual.grayscale(0.37, placement)) == .Cpu)
            assertExpandedStorage(ref actual, ref reference)
        }
    }

    for format in [PixelFormat.GrayAlphaF16, .GrayAlphaF32, .RGBAF16]
    {
        var input = Image.create(3, 5, format, alphaMode: .Premultiplied)
        for i in input.pixels.count
        {
            input.pixels[i] = cast(u8, (i * 43 + 17) & 255)
        }
        let original = input
        requireError(try input.grayscale(0.37, .Gpu), ImageProcessingError)
        assertExpandedStorage(ref input, ref original)
    }
}

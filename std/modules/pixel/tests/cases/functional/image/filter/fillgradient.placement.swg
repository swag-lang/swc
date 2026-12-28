using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let first = Color.fromArgb(219, 97, 33, 17)
    let last  = Color.fromArgb(7, 23, 123, 241)
    for format in PackedRearrangeTestFormats
    {
        for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or format.hasAlpha()
        {
            for size in [[1, 1], [1, 9], [9, 1], [7, 9], [17, 19]]
            {
                let input = expandTestImage(format, mode, size[0], size[1])
                var reference = input
                reference.fillGradient(first, last)
                var actual = input
                expect actual.fillGradientRowGpu(first, last, device)
                assertRearrangedImage(ref actual, ref reference)
            }
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)

    let corners = gradientWideCorners()
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = expandTestImage(format, .Straight, 1025, 4)
        var reference = input
        fillNativeCornerGradient(ref reference, ref corners)
        var actual = input
        expect actual.fillGradientCornersGpu(ref corners, device)
        assertRearrangedImage(ref actual, ref reference)
        let red = format == .RGBA8 ? 0_u64 : 2_u64
        Swag.require(actual.pixels[2 * cast(u64, actual.rowStride) + red] == 0)
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let compute: Gpu.IDevice = device
    let features = compute.features()
    if not (features.float32Rte and features.float32DenormPreserve and features.float32SignedZeroInfNanPreserve)
    {
        return
    }

    let corners = gradientContrastCorners()
    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        for size in [[1, 1], [1, 9], [9, 1], [7, 9], [17, 19], [251, 257]]
        {
            let input = expandTestImage(format, .Straight, size[0], size[1])
            var reference = input
            fillNativeCornerGradient(ref reference, ref corners)
            var actual = input
            expect actual.fillGradientCornersGpu(ref corners, device)
            assertRearrangedImage(ref actual, ref reference)
        }
    }
}

#test
{
    let corners = gradientContrastCorners()
    let input = expandTestImage(.RGBA16, .Premultiplied, 7, 9)
    var reference = input
    fillNativeCornerGradient(ref reference, ref corners)
    var actual = input
    let placement = expect actual.fillGradient(corners.topLeft, corners.topRight, corners.bottomLeft, corners.bottomRight, .Auto)
    Swag.require(placement == .Cpu)
    assertRearrangedImage(ref actual, ref reference)

    var error: Swag.Error
    discard catch actual.fillGradient(corners.topLeft, corners.topRight, corners.bottomLeft, corners.bottomRight, .Gpu) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref actual, ref reference)
}

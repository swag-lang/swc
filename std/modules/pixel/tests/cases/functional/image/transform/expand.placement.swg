using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let color = Color.fromArgb(127_u8, 31_u8, 149_u8, 237_u8)

    for format in PackedRearrangeTestFormats
    {
        for mode in [AlphaMode.Straight, .Premultiplied] where mode == .Straight or format.hasAlpha()
        {
            let input = expandTestImage(format, mode, 17, 9)
            let before = input
            for margin in ExpandTestMargins
            {
                let reference = input.expanded(margin.left, margin.top, margin.right, margin.bottom, color)
                let actual = expect input.expandedPackedGpu(margin.left, margin.top, margin.right, margin.bottom, color, device)
                assertExpandedStorage(ref actual, ref reference)
            }
            Swag.require(Slice.equals(input.pixels.toSlice(), before.pixels.toSlice()))
        }
    }
}

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let color = Color.fromArgb(0_u8, 223_u8, 13_u8, 121_u8)

    // One source pixel occupies a partial word. Growing to a three-pixel
    // row gives the output a separate one-byte tail.
    for format in [PixelFormat.RGB8, .BGR8]
    {
        let input = expandTestImage(format, .Straight, 1, 1)
        let reference = input.expanded(1, 0, 1, 0, color)
        let actual = expect input.expandedPackedGpu(1, 0, 1, 0, color, device)
        assertExpandedStorage(ref actual, ref reference)
    }
}

#test
{
    let input = expandTestImage(.RGBAF32, .Premultiplied, 17, 9)
    let reference = input.expanded(2, 1, -3, 2)
    let copied = expect input.expanded(2, 1, -3, 2, .Auto)
    Swag.require(copied.placement == .Cpu)
    assertRearrangedImage(ref copied.image, ref reference)

    var image = input
    let placement = expect image.expand(2, 1, -3, 2, .Cpu)
    Swag.require(placement == .Cpu)
    assertRearrangedImage(ref image, ref reference)

    for margin in [Swag.S32.Min, Swag.S32.Max, Swag.S32.Max - input.width]
    {
        var unchanged = input
        var error: Swag.Error
        discard catch unchanged.expand(margin, 0, 0, 0, .Gpu) into error
        Swag.require(error.value() is ImageProcessingError)
        assertRearrangedImage(ref unchanged, ref input)
    }
}

using Core

#test
{
    let device = expect Gpu.CpuDevice.open({checkShaders: true})
    defer Gpu.CpuDevice.close(device)
    let color = Color.fromArgb(139, 17, 107, 213)
    for format in PackedRearrangeTestFormats
    {
        for alpha in [AlphaMode.Straight, .Premultiplied] where alpha == .Straight or format.hasAlpha()
        {
            for size in [[1, 1], [1, 9], [9, 1], [7, 9], [17, 19]]
            {
                let input = expandTestImage(format, alpha, size[0], size[1])
                for mode in HslGpuTestModes where not (hslRgbPlane(mode) and format.isGrayscale())
                {
                    var reference = input
                    reference.fillHsl(mode, color)
                    var actual = input
                    expect actual.fillHslAxesGpu(mode, color, device)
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
    let color = Color.fromArgb(139, 17, 107, 213)
    var actual = expandTestImage(.BGRA8, .Straight, 3, 2)
    expect actual.fillHslAxesGpu(.GreenBlue, color, device)
    assertPixel(actual, 2, 0, Color.fromArgb(255, 17, 170, 127))
    assertPixel(actual, 0, 1, Color.fromArgb(255, 17, 0, 255))

    var hue = expandTestImage(.RGBA8, .Straight, 1, 3)
    expect hue.fillHslAxesGpu(.HueVert, color, device)
    assertPixel(hue, 0, 0, Color.fromRgb(255, 0, 0))
    assertPixel(hue, 0, 2, Color.fromRgb(0, 0, 255))
}

#test
{
    let color = Color.fromArgb(139, 17, 107, 213)
    let input = expandTestImage(.BGRA8, .Straight, 17, 19)
    for mode in [Image.FillHslType.HueSaturation, .HueLightness, .SaturationLightness]
    {
        var actual = input
        var error: Swag.Error
        discard catch actual.fillHsl(mode, .Gpu, color) into error
        Swag.require(error.value() is ImageProcessingError)
        assertRearrangedImage(ref actual, ref input)

        var reference = input
        reference.fillHsl(mode, color)
        let placement = expect actual.fillHsl(mode, .Auto, color)
        Swag.require(placement == .Cpu)
        assertRearrangedImage(ref actual, ref reference)
    }

    var gray = expandTestImage(.GrayAlphaF32, .Premultiplied, 7, 9)
    let before = gray
    var error: Swag.Error
    discard catch gray.fillHsl(.RedBlue, .Gpu, color) into error
    Swag.require(error.value() is ImageProcessingError)
    assertRearrangedImage(ref gray, ref before)
}

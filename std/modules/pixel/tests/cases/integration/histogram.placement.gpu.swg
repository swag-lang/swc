#global #[Swag.StrictSafety]
#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

using Core

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)

    for format in [PixelFormat.RGBA8, .BGRA8]
    {
        let input = histogramTieInput(format)
        for options in ByteHistogramTestOptions
        {
            let actual = expect input.histogram(options, .Gpu, device)
            let expected = input.histogram(options)
            Swag.require(actual.placement == .Gpu)
            assertHistogramsMatch(ref actual.histogram, ref expected)
        }
    }

    Swag.require(device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    let device = expect Gpu.VulkanDevice.open({requireHardwareCompute: true, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    let image = colorTableInput(.RGBA8)
    let thresholds = ClippingThresholds{0.25, 0.75}
    var actual = ImageHistogram.create(image.pixelFormat, thresholds)
    var expected = ImageHistogram.create(image.pixelFormat, thresholds)
    for area in [Math.Rectangle{}, {2, 3, 5, 7}, {100, 100, 9, 3}]
    {
        Swag.require(expected.add(ref image, area))
        let result = expect actual.add(ref image, area, .Gpu, device)
        Swag.require(result.completed and result.placement == .Gpu)
        assertHistogramsMatch(ref actual, ref expected)
    }
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

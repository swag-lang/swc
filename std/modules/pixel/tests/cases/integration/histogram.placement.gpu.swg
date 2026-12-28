#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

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

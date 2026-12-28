#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

func verifyVulkanSampleRange(hardware: bool) fail
{
    let device = try Gpu.VulkanDevice.open({requireHardwareCompute: hardware, validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    for format in SampleRangeFormats
    {
        let image = sampleRangeTestImage(format)
        for region in SampleRangeRegions[until SampleRangeRegions.count - 1]
        {
            let expected = image.sampleRange(region)
            if hardware
            {
                let actual = try image.sampleRange(region, .Gpu, device)
                Swag.require(actual.placement == .Gpu and actual.minimum == expected.minimum and actual.maximum == expected.maximum)
            }
            else
            {
                let actual = try image.sampleRangeGpu(region, device)
                Swag.require(actual.minimum == expected.minimum and actual.maximum == expected.maximum)
            }
        }
    }
    for format in AssociatedRangeFormats
    {
        let image = associatedRangeTestImage(format)
        for region in SampleRangeRegions[until SampleRangeRegions.count - 1]
        {
            let expected = image.sampleRange(region)
            if hardware
            {
                let actual = try image.sampleRange(region, .Gpu, device)
                Swag.require(actual.placement == .Gpu and actual.minimum == expected.minimum and actual.maximum == expected.maximum)
            }
            else
            {
                let actual = try image.sampleRangeGpu(region, device)
                Swag.require(actual.minimum == expected.minimum and actual.maximum == expected.maximum)
            }
        }
    }
    Swag.require(device.stats().stateMismatches == 0 and device.stats().validationMessages == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    expect verifyVulkanSampleRange(true)
}

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    expect verifyVulkanSampleRange(false)
}

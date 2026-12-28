#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    for extension in FrameReplacementFormats
    {
        let bytes = expect frameReplacementAnimationFixture(extension)
        let name = extension == ".webp" ? "test.webp" : "test.apng"
        expect checkFrameReplacementParity(name, bytes.toSlice(), device)
    }
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for extension in FrameReplacementFormats
    {
        let bytes = expect frameReplacementAnimationFixture(extension)
        let name = extension == ".webp" ? "test.webp" : "test.apng"
        expect checkFrameReplacementParity(name, bytes.toSlice())
    }
}

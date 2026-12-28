#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    for extension in FrameCompositionFormats
    {
        for repeatedOver in [false, true]
        {
            let bytes = expect frameCompositionAnimationFixture(extension, repeatedOver: repeatedOver)
            let name = extension == ".webp" ? "test.webp" : "test.apng"
            expect checkFrameCompositionParity(name, bytes.toSlice(), device, repeatedOver: repeatedOver)
        }
    }
    expect verifyAnimationAlphaGrid(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for extension in FrameCompositionFormats
    {
        for repeatedOver in [false, true]
        {
            let bytes = expect frameCompositionAnimationFixture(extension, repeatedOver: repeatedOver)
            let name = extension == ".webp" ? "test.webp" : "test.apng"
            expect checkFrameCompositionParity(name, bytes.toSlice(), repeatedOver: repeatedOver)
        }
    }
}

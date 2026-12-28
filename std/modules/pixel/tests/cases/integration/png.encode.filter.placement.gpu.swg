#global if #os == Swag.TargetOs.Windows or #os == Swag.TargetOs.Linux
#global private

#[Swag.TestTag("integration.renderer.vulkan")]
#test
{
    let device = expect Gpu.VulkanDevice.open({validation: not #hastag("Pixel.DisableVulkanValidation")})
    defer Gpu.VulkanDevice.close(device)
    expect verifyPngEncodeFilterDevice(device)
    Swag.require(device.stats().validationMessages == 0 and device.stats().stateMismatches == 0)
}

#[Swag.TestTag("integration.image.compute.hardware")]
#test
{
    for format in [PixelFormat.Gray8, .RGB8, .GrayAlpha16, .RGBA16]
    {
        let image = pngFilterPlacementImage(format, 159, 19)
        expect verifyPngFilteredFile(image, {filterPlacement: .Gpu}, null)
    }
}
